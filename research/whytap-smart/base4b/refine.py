"""Second Smart trial, paired with the original drafts without recomputing them."""
from bench import *
from meaning import assisted
job='smart2'
def prepare():
    rows,meta=loadgz(D/'smart1.key.gz')
    take=[r for r in rows if r['group'] in ('real','fresh','structure')]
    msg=messages(take)
    base={x['idx']:x for x in loadgz(D/'smart1.scored.gz') if x['variant']=='base'}
    pack=[];index=[]
    for r in take:
        i=r['idx'];m=msg[i]
        for kind,draft in [('assisted',None),('review',base[i]['text'])]:
            q=assisted(m,draft)
            assert q[1]['content'].split('\n\n')[0]==m[1]['content'].split('\n\n')[0]
            assert q[1]['content'].endswith(m[1]['content'][m[1]['content'].index('<transcript>\n'):])
            key=hashlib.sha256(compact(q).encode()).hexdigest()[:20]
            pack.append(dict(task='smart',id=key,messages=q,cap=240))
            index.append([i,kind,key])
    assert len(set(q['id'] for q in pack))==len(pack)==166
    assert not (D/'smart2.out.gz').exists()
    savegz(D/'smart2.in.gz',pack);savegz(D/'smart2.key.gz',[take,index])
    print('prompts',len(pack))
def merge():
    score(job)
    records=loadgz(D/'smart2.scored.gz')
    old=loadgz(D/'smart1.scored.gz')
    original={x['idx']:x for x in old if x['variant']=='base'}
    merged=[]
    for x in records:
        if x['variant']=='review':
            p=original[x['idx']]
            x['inp']+=p['inp'];x['out']+=p['out']
        else:merged.append(original[x['idx']])
        merged.append(x)
    savegz(D/'smart2.scored.gz',merged)
    import blind
    blind.build(job)
if __name__=='__main__':
    if len(sys.argv)==1:prepare()
    else:merge()
