from inputs import *
from metrics import *
from latency import run
from blind import hidden
def fetch(group,arm,ref):
    o=read(P/(arm+'-'+group+'.json'))
    assert o['gpu']=='NVIDIA L4' and o['precision']=='BF16'
    for k,r in o['records'].items():assert r==ref[k]
    return o['answers']
def decode(data,items):
    batch=[dict(data[o['id']],answer=o['answer']) for o in items]
    outputs=swift(batch)
    out={}
    for o,t in zip(items,outputs):
        v=o['arm']
        raw=data[o['id']]['raw']
        ok=not o['truncated'] and t.get('action')!='rejected'
        txt=t.get('text','') if ok else ''
        out[o['id'],v]=dict(reply=o['answer'],text=txt,valid=ok,action=t['action'],truncated=o['truncated'],tokens=o['outputN'],changed=txt!=raw)
    assert len(out)==len(items)
    return out
def panel(group,rows):
    if not (P/(group+'0.private')).exists():hidden(group,rows)
def table(group,src,x):
    rows=[[r['idx'],r,{v:x[r['idx'],v] for v in ARMS}] for r in src]
    freeze(P/(group+'.gz'),rows)
    if group=='held':lines('held.jsonl',[dict(case=r,**o) for i,r,o in rows])
    panel(group,{i:dict(data=dict(input=r['raw'],vocab=r['vocab']),outputs={v:o[v]['text'] for v in ARMS}) for i,r,o in rows})
    for v in ARMS:
        a=[o[v] for i,r,o in rows]
        print(group,v,'bad',sum(not o['valid'] for o in a),'pass',sum(o['action']=='pass' for o in a))
def public(group,ref):
    name='test' if group=='short' else 'long'
    pool=splitrows(name)
    fs=fixtures(pool)
    if name=='long':fs.update({r['idx']:r for r in fresh()})
    models=[fetch(group,v,ref) for v in ARMS]
    assert all([o['id'] for o in a]==[z[0] for z in thaw(P/(group+'.tok'))] for a in models)
    x=decode(fs,sum(models,[]))
    rows=[dict(case=r,**{v:{k:x[r['id']+'-'+k,v] for k in keys(r)} for v in ARMS}) for r in pool]
    lines(name+'.jsonl',rows)
    if name=='test':
        write('test_metrics.json',dict(stats=summary(rows),comparison={p:delta(rows,p) for p in ['RC','RT','CT']}))
        for v in ARMS:print('short',v,sumbatch(rows,v)[0])
    else:
        table('held',fresh(),x)
        review={}
        for row in rows:
            r=row['case']
            for k in ('a','b'):
                desc=dict(input=r[k],vocab=r['vocab'],facts=r['facts'],difference=r['delta'],variant={'a':'А','b':'Б'}[k])
                review[r['id']+'-'+k]=dict(data=desc,outputs={v:row[v][k]['text'] for v in ARMS})
        panel('facts',review)
def timed(ref):
    hist=historical()
    data={r['idx']:r for r in hist}
    items=[];obs=[]
    for j in range(4):
        group='speed'+str(j)
        arr=fetch(group,'paired',ref)
        q=thaw(P/(group+'.tok'))
        assert {o['id'] for o in arr}=={z[0] for z in q} and len(arr)==len(q)*6
        for i,z in enumerate(q):
            r=data[z[0]]
            cat='clean' if r['target']==PASS else ('short' if len(r['raw'].split())<20 else 'long')
            obsrow=dict(group=cat,shard=j)
            for v in ARMS:
                pair=[o for o in arr if o['id']==z[0] and o['arm']==v]
                assert [o['rep'] for o in pair]==[0,1] and sum(o['place'] for o in pair)==2
                assert all(1<o['ms']<300000 and o['inputN']==len(z[1]) for o in pair)
                obsrow[v]=dict(ms=[o['ms'] for o in pair],tokens=[o['outputN'] for o in pair],stable=pair[0]['answer']==pair[1]['answer'],
                    marker=pair[0]['answer'].strip()==PASS,order=[o['place'] for o in pair])
                items.append(pair[0])
            assert len({obsrow[v]['order'][0] for v in ARMS})==3
            obs.append(obsrow)
    assert len(obs)==59
    x=decode(data,items)
    assert len(x)==177
    random.Random(919).shuffle(obs)
    lines('speed.jsonl',obs)
    out=run(obs)
    write('timings.json',out)
    for name,d in out.items():print(name,d['n'],*[round(d[v]['p50']) for v in ARMS])
    table('real',hist,x)
if __name__=='__main__':
    for name,h in read('plan.json')['files'].items():assert sha(name)==h
    ref={'R':read('train.json')['base'],**{v:read(P/(v+'.records'))['64'] for v in 'CT'}}
    if 'speed' in sys.argv:timed(ref)
    if 'mixed' in sys.argv:public('mixed',ref)
    if 'short' in sys.argv:public('short',ref)
