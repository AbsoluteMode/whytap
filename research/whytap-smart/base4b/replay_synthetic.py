"""Replay stored public predictions with the Swift harness. No API calls or model needed."""
import json, tempfile, subprocess
from pathlib import Path
import smart_variant as sm,edit_variant as ed
ROOT=Path(__file__).resolve().parent
def read(name):return [json.loads(s) for s in (ROOT/name).read_text().splitlines() if s]
def render(r,m,key):
    if key=='base':return m
    tool=sm if r['task']=='smart' else ed
    args=[] if tool is sm else [r['previous'],r.get('before')]
    if key=='tool':return tool.tool_messages(m,*args)
    assert key in ('prompt','hint','both')
    return tool.variant(m,*args,prompt=key!='hint',algorithm=key!='prompt')
def main():
    rows=read('fixture/synthetic.jsonl')
    have=(ROOT/'synthetic-results.jsonl').is_file()
    answers={z['source']['idx']:z['outputs'] for z in read('synthetic-results.jsonl')} if have else {}
    tasks=[];ref=[]
    for item in rows:
        r,m=item['row'],item['messages']
        for k in ('base','prompt','hint','both','tool'):
            prompt=render(r,m,k)
            if r.get('vocab'):
                assert json.loads(prompt[1]['content'].split('\n\n')[0][7:])==r['vocab']
            if r['task']=='smart':
                assert prompt[1]['content'].endswith(m[1]['content'][m[1]['content'].index('<transcript>\n'):])
            if not have:continue
            saved=answers[r['idx']][k]
            a=saved['answer']
            if r['task']=='smart':
                assert saved['text']==(r['raw'] if a=='<WHYTAP_PASS>' else a)
            else:
                tasks.append(dict(r,answer=ed.tool_decode(a,r['previous']) if k=='tool' else a))
                ref.append(saved)
        if r['task']=='edit':
            tasks.append(dict(r,answer=json.dumps(r['target'],ensure_ascii=False)))
            ref.append(dict(action=r['target'][0],text=r['expected']))
    if (ROOT/'structure-round2.jsonl').is_file():
        from meaning import assisted
        inputs={x['row']['idx']:x for x in rows if x['row']['group']=='structure'}
        round2=read('structure-round2.jsonl')
        assert len(round2)==len(inputs)==24 and set(inputs)=={x['source']['idx'] for x in round2}
        for item in round2:
            r=item['source'];i=r['idx'];m=inputs[i]['messages'];pred=item['outputs']
            assert r==inputs[i]['row'] and pred['base']==answers[i]['base']
            for k in ('assisted','review'):
                q=assisted(m,pred['base']['text'] if k=='review' else None)
                assert q[1]['content'].endswith(m[1]['content'][m[1]['content'].index('<transcript>\n'):])
                assert json.loads(q[1]['content'].split('\n\n')[0][7:])==r['vocab']
                assert pred[k]['text']==(r['raw'] if pred[k]['answer']=='<WHYTAP_PASS>' else pred[k]['answer'])
        print('Additional Smart predictions:',2*len(round2))
    if (ROOT/'order-results.jsonl').is_file():
        from ordered import fields,examples
        inputs={x['row']['idx']:x for x in rows if x['row']['task']=='edit'}
        edits=read('order-results.jsonl')
        assert len(edits)==len(inputs)==182 and set(inputs)=={x['source']['idx'] for x in edits}
        for item in edits:
            r=item['source'];i=r['idx'];m=inputs[i]['messages'];pred=item['outputs']
            assert r==inputs[i]['row']
            for v in ('base','prompt'):
                old=render(r,m,v)
                original=json.loads(old[1]['content'].rsplit('\n\n',1)[1])
                assert pred[v+'_'+next(iter(original))]==answers[i][v]
                for order in ('previous','speech'):
                    new=fields(old,order)
                    payload=json.loads(new[1]['content'].rsplit('\n\n',1)[1])
                    assert payload==original and next(iter(payload))==order
            q=examples(render(r,m,'prompt'))
            assert q[1]['content']==fields(m,'previous')[1]['content']
            for key,answer in pred.items():
                tasks.append(dict(r,answer=answer['answer']))
                ref.append(answer)
        print('Controlled Edit predictions:',len(edits)*5)
    from unfinished import incomplete,live_answer
    assert live_answer("замени на", "ru", False, lambda:"final")=="final"
    assert live_answer("замени на", "ru", True, lambda:1/0)=='["wait",[],""]'
    for pair in rows:
        r=pair['row']
        if r['task']=='edit' and incomplete(r['speech'],r['lang'],r['live']):
            tasks.append(dict(r,answer=live_answer(r['speech'],r['lang'],r['live'],lambda:1/0)))
            ref.append(dict(action='wait',text=r['previous']))
    with tempfile.TemporaryDirectory() as temp:
        cli=Path(temp)/'replay'
        subprocess.run(['swiftc','-parse-as-library',*sorted((ROOT/'fixture/swift').glob('*.swift')),'-o',cli],check=True)
        out=subprocess.run([cli,'score'],input=json.dumps(tasks,ensure_ascii=False).encode(),stdout=subprocess.PIPE,check=True)
        got=[json.loads(line) for line in out.stdout.split(b'\n') if line.strip()]
        assert len(got)==len(ref)
        for a,b in zip(got,ref):
            assert (a['action'],a.get('text',''))==(b['action'],b['text'])
        if (ROOT/'order-results.jsonl').is_file():
            # Compile a separate candidate in this temporary directory only.
            f=ROOT/'fixture/swift/DropEditRequest.swift'
            source=f.read_text()
            old='let payload = try JSONEncoder().encode('
            assert source.count(old)==1
            candidate=source.replace(old,'let encoder = JSONEncoder()\n        encoder.outputFormatting = [.sortedKeys]\n        let payload = try encoder.encode(')
            patched=Path(temp)/f.name
            patched.write_text(candidate)
            files=[patched if g==f else g for g in sorted((ROOT/'fixture/swift').glob('*.swift'))]
            subprocess.run(['swiftc','-parse-as-library',*files,'-o',cli],check=True)
            out=subprocess.run([cli],input=json.dumps([x['row'] for x in inputs.values()],ensure_ascii=False).encode(),stdout=subprocess.PIPE,check=True)
            ordered=[json.loads(line)['messages'] for line in out.stdout.split(b'\n') if line.strip()]
            assert len(ordered)==len(inputs)
            for original,result in zip(inputs.values(),ordered):
                assert result==fields(original['messages'],'previous'),original['row']['idx']
            print('Swift sortedKeys matched requests:',len(ordered))
    for task,expected,actual in zip(tasks,ref,got):
        if 'exact' in expected:
            assert expected['exact']==(not expected['truncated'] and actual['action']==task['target'][0] and actual.get('text','')==task['expected'])
    print('Synthetic cases:',len(rows),'Swift checks:',len(ref),'stored predictions:',len(answers))
if __name__=='__main__': main()
