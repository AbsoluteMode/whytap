"""Verify the frozen public corpus without inference, credentials or network. Requires Swift."""
import gzip,json,re,hashlib,subprocess,tempfile,unicodedata
from collections import defaultdict
from pathlib import Path
R=Path(__file__).parent
def read(name):return json.loads((R/name).read_text())
def lines(name):return [json.loads(x) for x in (R/name).read_text().splitlines()]
def pack(x):return json.dumps(x,ensure_ascii=False,separators=(',',':'))
def norm(s):return ' '.join(re.findall(r'\w+',unicodedata.normalize('NFKC',s).casefold().replace('ё','е')))
def grams(s):
    words=norm(s).split()
    return {tuple(words[i:i+8]) for i in range(len(words)-7)}
def run(exe,rows,score=False):
    a=subprocess.run([exe]+(['score'] if score else []),input=pack(rows).encode(),stdout=subprocess.PIPE,check=True)
    return list(map(json.loads,a.stdout.splitlines()))
def verify():
    hashes=read('manifest.json')
    for f,h in hashes.items():assert hashlib.sha256((R/f).read_bytes()).hexdigest()==h,f
    summary=read('audit/summary.json')
    audits=lines('audit/decisions.jsonl')
    kept={a['id'] for a in audits if not a['reason']}
    assert len(audits)==len({r['id'] for r in audits})==summary['parsed']
    assert all(r['sonnet']==r['sol']=='OK' for r in audits if not r['reason'])
    assert {r['id'] for r in read('audit/excluded.json')}=={r['id'] for r in audits}-kept
    seen=set();sources=set();train8=set();setscenes=defaultdict(set);pairs=defaultdict(list)
    inputs=set()
    with tempfile.TemporaryDirectory() as tmp:
        exe=str(Path(tmp)/'replay')
        subprocess.run(['swiftc','-parse-as-library',*sorted((R/'swift').glob('*.swift')),'-o',exe],check=True)
        for split in ('train','test'):
            for t in ('smart','edit'):
                rows=lines('data/'+t+'/'+split+'.jsonl')
                with gzip.open(R/'data'/t/(split+'.messages.jsonl.gz'),'rt',encoding='utf-8') as handle:
                    gold=[json.loads(line) for line in handle]
                assert len(rows)==len(gold)==summary[split][t]['count']
                for r,q,m in zip(rows,gold,run(exe,rows),strict=True):
                    assert r['id']==q['id'] and q['id'] not in seen and r['split']==q['split']==split
                    assert r['task']==t and q['messages']==m['messages']
                    assert q['target']==(r['target'] if t=='smart' else pack(r['target']))
                    seen.add(q['id'])
                    assert pack(m) not in inputs
                    inputs.add(pack(m))
                    raw=r['raw'] if t=='smart' else r['previous']+' '+r['speech']
                    if split=='train':
                        train8.update(grams(raw));sources.add(norm(raw))
                    else:
                        assert not r['replay'] and not train8.intersection(grams(raw)) and norm(raw) not in sources
                    if 'scene' in r:setscenes[split].add(r['scene'])
                    if 'pair' in r:pairs[r['pair']].append(r)
                if t=='edit':
                    out=run(exe,[dict(r,answer=pack(r['target'])) for r in rows],True)
                    assert len(out)==len(rows)
                    for r,a in zip(rows,out):
                        assert r['live'] and a['action']==r['target'][0] and a['text']==r['expected'],r['id']
                print('verified',t,split,len(rows))
    assert not setscenes['train']&setscenes['test']
    assert seen==kept=={r['id'] for r in lines('audit/lengths.jsonl')}
    for k,items in pairs.items():
        a,b=sorted(items,key=lambda q:q['id'])
        assert a['split']==b['split'] and a['vocab']==b['vocab'] and a['scene']==b['scene']
        if a['task']=='edit':
            assert all(a[t]==b[t] for t in ('previous','speech','mode'))
            assert a['precedingCommand']!=b['precedingCommand'] and a['expected']!=b['expected']
        else:
            assert any(w in a['target'] and w not in a['raw'] for w in a['vocab'])
            assert not any(w in (b['raw'] if b['target']=='<WHYTAP_PASS>' else b['target']) for w in b['vocab'])
    print('OK',len(kept),'records,',len(pairs),'pairs')
if __name__=='__main__':verify()
