from pack_data import *
import statistics, tempfile, subprocess, check_edit, math, sys
from pathlib import Path
from collections import Counter
import unicodedata

def evaluate(exe,folder,label,index):
    byid={}
    for task in sorted(set(r['task'] for r in index.values())):
        path=folder/(label+'-'+task+'.jsonl')
        rows=read(path)
        assert len(rows)==len(set(r['id'] for r in rows))==sum(c['task']==task for c in index.values())
        for r in rows:
            i=r['id']
            case=index[i]
            assert case['task']==task
            byid[i]=dict(r,task=task,group=case['group'],lang=case['lang'])
    edits=[]
    for i,r in byid.items():
        c=index[i]
        if r['task']=='edit':
            target=c.get('target')
            edits.append(dict(id=i,previous=c['previous'],speech=c['speech'],mode=c['mode'],
                              target=edit.encode(target),answer=r['answer']))
        else:
            ans=r['answer'].strip().replace('\r\n','\n')
            r['visible']=c['raw'] if ans==P else ans
            r['valid']=bool(ans) and not r['truncated'] and not (P in ans and ans!=P)
            r['exact']=r['valid'] and ans==c.get('target')
    results=subprocess.check_output([exe],input=json.dumps(edits,ensure_ascii=False),text=True)
    parsed=[json.loads(line) for line in results.splitlines()]
    assert len(parsed)==len(edits)
    for d in parsed:
        r=byid[d['id']]
        r.update(visible=d.get('text',''),valid=d['result'] not in ('invalid_json','rejected_tuple') and not r['truncated'],
                 exact=d['result']=='pass' and not r['truncated'],decoder=d['result'],action=d.get('action'))
    for i,r in byid.items():
        c=index[i]
        if r['group']=='intent':
            def matches(t):
                txt=unicodedata.normalize("NFC",t).casefold()
                return all(x.casefold() in txt for x in c['must']) and not any(x.casefold() in txt for x in c['avoid'])
            expected=(c['expected'] if r['task']=='edit' else c['raw'] if c['target']==P else c['target'])
            assert matches(expected)
            r['intent']=r['valid'] and matches(r['visible'])
            r['variant']=c['variant']
    return byid
def describe(rows):
    a=sorted(r['ms'] for r in rows)
    d=dict(n=len(rows),exact=sum(r['exact'] for r in rows),invalid=sum(not r['valid'] for r in rows),
           median_ms=statistics.median(a),p95_ms=a[math.ceil(.95*len(a))-1],peak_gb=max(r['peak_gb'] for r in rows))
    for k in ('name','intent'):
        if k in rows[0]:d[k]=sum(r[k] for r in rows)
    return d
def summarize(byid):
    out={}
    for t in ('smart','edit'):
        rows=[r for r in byid.values() if r['task']==t]
        out[t]={'all':describe(rows)}
        for k in ('group','variant','lang'):
            for v in sorted(set(r[k] for r in rows if k in r)):
                out[t][v]=describe([r for r in rows if r.get(k)==v])
    intent=[r for r in byid.values() if r['group']=='intent']
    out['intent']=describe(intent)
    return out
def main(folder,labels):
    # This archive only ships synthetic predictions and aggregated private metrics.
    _,index=datasets(private=False,train=False)
    check_edit.BUILD.mkdir(exist_ok=True,mode=0o700)
    with tempfile.TemporaryDirectory(dir=check_edit.BUILD) as tmp:
        exe=check_edit.compile_replay(Path(tmp))
        for label in labels:
            rows=evaluate(exe,folder,label,index)
            report=summarize(rows)
            print(label,report['intent'])
            for t in ('smart','edit'):
                for key in ('all','original','multilingual','validation','diagnostic'):
                    if key in report[t]:print(t,key,report[t][key])
            (folder/f'{label}.json').write_text(json.dumps(report,indent=2))
            write(folder/f'{label}.evaluated',[r for r in rows.values() if not r['id'].startswith('local-')])
if __name__=='__main__':main(Path(sys.argv[1]),sys.argv[2:])
