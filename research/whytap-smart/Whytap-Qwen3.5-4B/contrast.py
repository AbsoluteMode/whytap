from mac_eval import *
import sys
def fixture():
    items=read("probe_intent.jsonl")
    assert len(items)==48
    assert Counter(c['lang'] for c in items)==Counter({s:8 for s in ('ru','en','de','fr','pt','es')})
    out=[]
    for i,c in enumerate(items):
        assert norm(c['raw'])==norm(c['asr'])
        for k in ('raw','asr'):
            v=pack(dict(task='smart',lang=c['lang'],raw=c[k]),f"contrast-{i:02}-{k}",'test')
            out.append(v)
    return out
def report(label):
    src=read("probe_intent.jsonl")
    rows=read('contrast/'+label+'-smart.jsonl')
    assert len(rows)==96 and len(set(key(r) for r in fixture()))==48
    out=[]
    for r in rows:
        _,i,k=r['id'].split('-')
        c=src[int(i)]
        ans=r['answer'].strip()
        def valid(t):
            t=t.casefold()
            return all(x.casefold() in t for x in c['must']) and not any(x.casefold() in t for x in c['avoid'])
        assert valid(c['target'])
        out.append(dict(id=r['id'],variant=k,lang=c['lang'],skip=ans==P,match=ans!=P and not r['truncated'] and valid(ans),exact=ans==c['target']))
    summary={}
    for k in ('raw','asr'):
        d=[r for r in out if r['variant']==k]
        summary[k]={q:sum(c[q] for c in d) for q in ('skip','match','exact')}
    print(label,summary)
    Path('contrast/'+label+'.json').write_text(json.dumps(summary,indent=2))
if __name__=='__main__':
    d=Path('contrast');d.mkdir(exist_ok=True)
    label=sys.argv[1]
    sub=d/label;sub.mkdir(exist_ok=True)
    adapter=None if label=='base' else Path('mlx' if label=='lora' else 'mlx2')
    rows=fixture()
    assert set(map(key,rows)).isdisjoint(set(map(key,read('train.jsonl')+held())))
    bench('smart',rows,sub,adapter,Path('mac4'))
    (sub/(('lora' if adapter else 'base')+'-smart.jsonl')).rename(d/(label+'-smart.jsonl'))
    report(label)
