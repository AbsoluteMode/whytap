#!/usr/bin/env python3
"""Replay synthetic Edit replies through Whytap 2018's Swift decoder (macOS).
  python3 -B check_edit.py baseline-edit.jsonl
  python3 -B check_edit.py --jsonl <other.jsonl>
Source at a1a04cb1c is read with git show (no checkout or package build).
Set WHYTAP_CHECKOUT for a different local clone containing that commit.
Uses plain text, no output-language hint, no user-configured filler words.
Scores the returned action and exact final text after Swift applies patches.
No model requests, app launch, parsing repairs, or changes to result files.
"""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
import edit

SRC = Path(__file__).resolve().parent
REV = 'a1a04cb1c70ae8807790153db64a4e76161f91d1'
ROOT = os.environ.get('WHYTAP_CHECKOUT', str(Path(__file__).resolve().parents[3]))
BUILD = SRC / 'swiftcheck'

# None of these networking, formatting or configuration APIs are invoked.
HARNESS = r'''
import Foundation
enum ProviderAccount: Equatable, Sendable {}
struct DirectLLMRoute {
    struct Usage { let account: ProviderAccount }
    struct Endpoint { let baseURL: URL; let pinnedProvider: String? }
    let endpoint: Endpoint
    let usageContext: Usage?
    let model: String
}
struct OpenRouterChatMessage {}
enum OpenRouterLLMError: Error { case emptyContent }
enum SmartFormattingProfile: Equatable, Sendable {
    case plain
    var usesRichPaste: Bool { false }
}
struct SmartRichTextPaste {
    let plainText: String
    static func make(_ value: String) async -> Self? { fatalError("unexpected rich text") }
}
enum PostProcessor {
    __PASS_MARKER__
    static var writingRules: String { fatalError("unexpected prompt") }
    static var terminology: String { fatalError("unexpected prompt") }
    static func openRouterMessages(transcript: String, targetApp: String?, language: String?,
        outputLanguage: String?, transcriptionMode: String?, formatting: SmartFormattingProfile,
        instructions: String) -> [OpenRouterChatMessage] { fatalError("unexpected prompt") }
}
struct Fixture: Decodable {
    let id: String
    let previous: String
    let speech: String
    let mode: TranscriptionMode
    let target: String
    let answer: String
}
struct Outcome: Encodable {
    let id: String
    let expectedAction: String
    let expectedText: String
    let action: String?
    let text: String?
    let result: String
    let error: String?
}
@main struct Replay {
    static func main() async throws {
        let cases = try JSONDecoder().decode([Fixture].self, from: FileHandle.standardInput.readDataToEndOfFile())
        for data in cases {
            let req = DropEditRequest(previous: data.previous, speech: data.speech, mode: data.mode,
                                      outputLanguage: nil, formatting: .plain)
            let expected = try await req.decode(data.target, fillerTerms: [])
            var actual: DropEditRequest.Result? = nil
            var reason: String? = nil
            var result: String
            do {
                actual = try await req.decode(data.answer, fillerTerms: [])
                if actual?.action != expected.action { result = "wrong_action" }
                else if actual?.text != expected.text { result = "wrong_text" }
                else { result = "pass" }
            } catch {
                if (try? JSONSerialization.jsonObject(with: Data(data.answer.utf8), options: [.fragmentsAllowed])) == nil {
                    result = "invalid_json"
                } else {
                    result = "rejected_tuple"
                }
                let e = error as NSError
                reason = (e.userInfo[NSDebugDescriptionErrorKey] as? String) ?? String(describing:error)
            }
            let out = Outcome(id: data.id, expectedAction: expected.action.rawValue,
                expectedText: expected.text, action: actual?.action.rawValue, text: actual?.text,
                result: result, error: reason)
            print(String(decoding: try JSONEncoder().encode(out), as: UTF8.self))
        }
    }
}
'''

def source(path):
    return subprocess.check_output(
        ['git', '-C', ROOT, 'show', REV + ':Sources/Sidekey/' + path + '.swift'],
        env=dict(os.environ, GIT_NO_LAZY_FETCH='1'), text=True)

def compile_replay(folder):
    # Use the exact files for the decoder, speech normalization and plain-text filters.
    swifts = []
    def put(name, content):
        path = folder / (name + '.swift')
        path.write_text(content, encoding='utf-8')
        swifts.append(str(path))
    for module in ('DropEdit/DropEditRequest', 'DropEdit/DropEditSpeech', 'Settings/TranscriptionMode',
                   'Filler/DropFillerFilter', 'DropPunctuationSpacing'):
        put(module.split('/')[-1], source(module))
    policy = source('DropOutputPolicy')
    put('DropOutputPolicy', policy[:policy.index('    /// Provider bodies')] + '}\n')
    rich = source('SmartRichTextPaste')
    put('SmartMarkdownProtection', 'import Foundation\n' + rich[rich.index('enum SmartMarkdownProtection {'):])
    marker, = [line for line in source('PostProcessor').splitlines() if 'static let passMarker =' in line]
    put('Replay', HARNESS.replace('__PASS_MARKER__',marker))
    exe = folder / 'replay'
    subprocess.run(['swiftc','-parse-as-library','-module-cache-path',str(BUILD/'modules'),
                    '-o',str(exe),*swifts],check=True,env=dict(os.environ,TMPDIR=str(folder)))
    return exe

def replay(exe, path):
    suite = {r['id']:r for r in edit.cases()}
    records = []
    with path.open(encoding='utf-8') as src:
        for line in src:
            if not line.strip():
                continue
            row = json.loads(line)
            case = suite[row['id']]
            payload = json.loads(case['messages'][-1]['content'].rsplit('\n\n',1)[1])
            records.append(dict(payload,id=case['id'],mode=case['mode'],target=case['target'],answer=row['answer']))
    if not records:
        raise ValueError('Empty file ' + str(path))
    data = json.dumps(records,ensure_ascii=False)
    results = subprocess.check_output([str(exe)],input=data,text=True)
    parsed = [json.loads(x) for x in results.splitlines()]
    if [r['id'] for r in parsed] != [q['id'] for q in records]:
        raise RuntimeError('Incomplete decoder results')
    return parsed

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('paths',nargs='*',type=Path,default=[SRC/'baseline-edit.jsonl'])
    parser.add_argument('--jsonl',action='store_true',help='emit one result per input line to stdout')
    args = parser.parse_args()
    BUILD.mkdir(mode=0o700,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=BUILD) as folder:
        exe=compile_replay(Path(folder))
        for path in args.paths:
            rows=replay(exe,path)
            summary=Counter(r['result'] for r in rows)
            print(path.name,len(rows),'responses',len({r['id'] for r in rows}),'unique',dict(summary),
                  file=sys.stderr if args.jsonl else sys.stdout)
            for row in rows:
                if args.jsonl or row['result']!='pass':
                    print(json.dumps(row,ensure_ascii=False))

if __name__=='__main__':
    main()
