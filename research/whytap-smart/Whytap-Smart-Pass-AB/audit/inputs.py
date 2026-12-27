from policy import *
def items():
    pool=[]
    for name in ['terms','repeats','corrections','ready']:
        a=load(name+'.jsonl')
        assert len(a)==(12 if name=='ready' else 20)
        for j,r in enumerate(a):
            if name!='ready':
                assert simple(r['plain'])==simple(r['dirty']) and words(r['clean'])!=words(r['dirty']),(name,j)
                assert all(r[k][0].isupper() and len(r[k].split())<=20 and r[k][-1] in '.!?…' for k in ('clean','dirty')),(name,j)
                if name=='terms':assert r['term'] in r['vocab'] and r['term'] in r['clean'] and r['term'] not in r['dirty']
                else: assert all(t.casefold() not in r['clean'].casefold() for t in r['vocab']),(name,j)
            pool.append(dict(id=name+str(j),kind=name,split='ready' if name=='ready' else 'test',**r))
    pool.extend(r for r in load(AB/'cases.jsonl') if r['kind']=='long')
    return pool
def keys(r):
    return {'long':['a','b'],'ready':['clean'],'test':['clean','dirty','plain']}[r['split']]
def real():
    return [dict(r,split='real',condition='on') for r in thaw(P.parent/'eval.key.gz') if r['task']=='smart' and r['group'] in ('real','fresh')]
def fixtures(pool):
    out={}
    for r in pool:
        for k in keys(r):
            idx=r['id']+'-'+k
            out[idx]=dict(idx=idx,task='smart',lang='ru',raw=r[k],vocab=r['vocab'],condition=k,split=r['split'])
    return out
def prepare():
    pool=items()
    historical=real()
    assert len(historical)==59
    lines("cases.jsonl",pool)
    fs=fixtures(pool)
    assert len(fs)==224
    seen={simple(r[k]) for fn in (D/'data/smart/train.jsonl',D/'data/smart/test.jsonl',Path(os.environ['PRIOR'])/'smart/train.jsonl') for r in load(fn) for k in ('raw','target')}
    seen.update(simple(r['raw']) for r in historical)
    seen.update(simple(r[k]) for r in load(AB/'cases.jsonl') if r['kind']!='long' for k in ('clean','dirty','plain'))
    for r in pool:
        phrases={simple(r[k]) for k in keys(r)}
        assert not phrases&seen,r['id']
        seen.update(phrases)
    allrows=list(fs.values())+historical
    ms=[x['messages'] for x in swift(allrows)]
    a=encode(ms)
    b=encode([full(m) for m in ms])
    assert len(a)==len(b)==283 and all(len(x)-len(y)==45 for x,y in zip(a,b))
    toks={r['idx']:[r['idx'],x,y] for r,x,y in zip(allrows,a,b)}
    history={z[0]:z[-1] for z in thaw(F/'archive.tok')}
    assert all(toks[r['idx']][1]==history[r['idx']] for r in historical)
    # Identical batches by membership and order. Only tokenized input, no targets.
    for split in ('test','long'):
        ids=[i for i,r in fs.items() if r['split']==split]
        ids.sort(key=lambda i:len(toks[i][1]))
        freeze(P/(split+'.tok'),[toks[i] for i in ids])
    # Six L4 workers. Balance by length independently within each stratum.
    def kind(r):
        if r['split']=='ready':return 'long-clean'
        if r['target']==PASS:return 'real-clean'
        return 'real-long' if len(r['raw'].split())>=20 else 'real-short'
    speedrows=historical+[r for r in fs.values() if r['split']=='ready']
    shards=[[] for _ in range(6)]
    for label in ('long-clean','real-clean','real-long','real-short'):
        chunk=sorted((r for r in speedrows if kind(r)==label),key=lambda r:-len(r['raw'].split()))
        for j,r in enumerate(chunk):
            lane=j%6 if j//6%2==0 else 5-j%6
            shards[lane].append(toks[r['idx']])
    for j,shard in enumerate(shards):
        random.Random(5354+j).shuffle(shard)
        freeze(P/('speed%d.tok'%j),shard)
    assert len(set(z[0] for shard in shards for z in shard))==71
    warm=next(r for r in fs.values() if r['idx']=='terms0-dirty')
    freeze(P/'warm.tok',toks[warm['idx']])
    write(P/'eval.json',{f.stem:sha(f) for f in P.glob('*.tok') if f.stem!='full'})
    print('Eval',len(allrows),'speed shards',list(map(len,shards)),collections.Counter(map(kind,speedrows)))
if __name__=='__main__':prepare()
