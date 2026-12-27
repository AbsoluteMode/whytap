"""Reproduce the two controlled comparisons and keep individual predictions inspectable."""
import collections,json,sys,tempfile
from pathlib import Path
import smart,edit,check_edit
def load(path):
    records=[json.loads(line) for line in path.read_text().splitlines()]
    assert len(set(r['id'] for r in records))==len(records)
    return {r['id']:r for r in records}
def measure(root):
    dataset={}
    for task,mod in [('smart',smart),('edit',edit)]:
        cases={c['id']:c for c in mod.cases() if c['split']=='test'}
        paths={'local':Path('baseline-'+task+'.jsonl'),'base':root/('base-'+task+'.jsonl'),'lora':root/('lora-'+task+'.jsonl')}
        raw={k:load(p) for k,p in paths.items()}
        assert all(set(rows)==set(cases) for rows in raw.values())
        if task=='edit':
            check_edit.BUILD.mkdir(exist_ok=True,mode=0o700)
            with tempfile.TemporaryDirectory(dir=check_edit.BUILD) as folder:
                exe=check_edit.compile_replay(Path(folder))
                scored={k:{r['id']:r for r in check_edit.replay(exe,p)} for k,p in paths.items()}
        rows=[]
        for idx,c in cases.items():
            inp=c['messages'][1]['content'].rsplit('\n\n',1)[-1]
            record=dict(id=idx,kind=c['kind'],input=inp,target=c['target'])
            if task=='edit':
                record['mode']=c['mode']
                record['expectedText']=scored['base'][idx]['expectedText']
            for k,raw_answers in raw.items():
                answer=raw_answers[idx]['answer']
                if task=='smart':
                    val='pass' if smart.score(c,answer) else 'different'
                    text=inp.split('\n',1)[1].rsplit('\n',1)[0] if answer.strip()=="<WHYTAP_PASS>" else answer
                else:
                    summary=scored[k][idx]
                    val=summary['result']
                    text=summary.get('text')
                if raw_answers[idx].get('truncated'): val='truncated'
                record[k]=dict(answer=answer,result=val,text=text)
            rows.append(record)
        dataset[task]=rows
        for arm in ('local','base','lora'):
            print(task,arm,dict(collections.Counter(r[arm]['result'] for r in rows)))
        for r in rows:
            if r['base']['result']!='pass' or r['lora']['result']!='pass':
                print(r['id'],*(r[arm]['result']+' '+str(r[arm]['text'] if r[arm]['text'] is not None else r[arm]['answer']) for arm in ['base','lora']),sep=' | ')
    (root/'comparison.json').write_text(json.dumps(dataset,ensure_ascii=False,indent=2))
if __name__=='__main__':measure(Path(sys.argv[1]))
