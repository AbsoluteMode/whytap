from prep import *
def phrases(ts,n):
    out=set()
    for txt in ts:
        x=words(txt.casefold().replace('ё','е'))
        out.update(tuple(x[i:i+n]) for i in range(len(x)-n+1))
    return out
rows=load('cases.jsonl')
v3=load(Path(os.environ['PRIOR'])/'smart/train.jsonl')
v4=load(D/'data/smart/train.jsonl')
changed=load('train_delta.jsonl')
def strings(data):
    return [r[k] for r in data for k in ('raw','target') if r[k]!='<WHYTAP_PASS>']
dev=[r[k] for r in rows if r['split']=='dev' for k in ('plain','clean','dirty')]
held=[r[k] for r in rows if r['split']=='test' for k in ('plain','clean','dirty')]+[r[k] for r in rows if r['split']=='long' for k in ('a','b')]
result={}
for name,source in [('v3',v3),('v4',v4),('reformatted',[dict(r,raw=r['after']) for r in changed])]:
    t=strings(source)
    hint={w.casefold() for r in source for w in r.get('vocab',[])}
    data=result[name]=dict(rows=len(source))
    for label,q in [('dev',dev),('test',held)]:
        terms=[r['term'] for r in rows if r['kind']=='terms' and r['split']==label]
        data[label]=dict(inputs=len(q),sameNormalized=len(set(map(simple,t))&set(map(simple,q))),ngrams6=len(phrases(t,6)&phrases(q,6)),ngrams8=len(phrases(t,8)&phrases(q,8)),
            inHint=[w for w in terms if w.casefold() in hint],inTarget=[w for w in terms if any(w.casefold() in r['target'].casefold() for r in source)])
result['dev_test']=dict(sameNormalized=len(set(map(simple,dev))&set(map(simple,held))),ngrams6=len(phrases(dev,6)&phrases(held,6)))
print(result)
write('overlap.json',result)
