"""Counterbalanced order experiment. Reuse earlier calls for exact matches."""
from bench import *
from ordered import fields,examples
job='edit2'
def load():
    rows,idx=loadgz(D/'edit1.key.gz')
    data={x['id']:x for x in loadgz(D/'edit1.in.gz')}
    msgs={(i,v):data[k]['messages'] for i,v,k in idx}
    return [r for r in rows if r['task']=='edit'],msgs
def prepare():
    rows,msgs=load()
    index=[];send={}
    for r in rows:
        i=r['idx']
        for v in ('base','prompt','examples'):
            orig=msgs[i,'prompt' if v=='examples' else v]
            first=next(iter(json.loads(orig[1]['content'].rsplit('\n\n',1)[1])))
            assert fields(orig,first)==orig
            if v=='examples':m=examples(orig)
            else:m=fields(orig,'previous' if first=='speech' else 'speech')
            k=hashlib.sha256(compact(m).encode()).hexdigest()[:20]
            send[k]=dict(task='edit',id=k,messages=m,cap=144)
            index.append([i,v,k])
    assert not (D/'edit2.out.gz').exists()
    savegz(D/'edit2.in.gz',list(send.values()));savegz(D/'edit2.key.gz',[rows,index])
    print('order controls',len(rows),len(send))
def merge():
    from tables import export
    score(job)
    rows,msgs=load()
    other={(x['idx'],x['variant']):x for x in loadgz(D/'edit2.scored.gz')}
    original={(x['idx'],x['variant']):x for x in loadgz(D/'edit1.scored.gz')}
    items=[];stats=[]
    for r in rows:
        i=r['idx']
        saved={}
        def add(kind,x):
            saved[kind]={k:x[k] for k in ('answer','action','text','exact','truncated','inp','out')}
        for v in ('base','prompt'):
            first=next(iter(json.loads(msgs[i,v][1]['content'].rsplit('\n\n',1)[1])))
            for order in ['speech','previous']:
                add(v+'_'+order,(original if first==order else other)[i,v])
        add('examples',other[i,'examples'])
        items.append(dict(source=r,outputs=saved))
    for group in ('live','transfer','vocab'):
        part=[x for x in items if x['source']['group']==group]
        sessions={x['source'].get('session') for x in part}
        for v in saved:
            answers=[x['outputs'][v] for x in part]
            core=[x['outputs']['base_previous'] for x in part]
            s=dict(group=group,method=v,n=len(part),exact=sum(x['exact'] for x in answers),
                wins=sum(x['exact'] and not y['exact'] for x,y in zip(answers,core)),
                losses=sum(y['exact'] and not x['exact'] for x,y in zip(answers,core)),
                valid=sum(x['action']!='rejected' for x in answers),
                truncated=sum(x['truncated'] for x in answers),median_input=st.median(x['inp'] for x in answers))
            if group!='vocab':
                s.update(sessions=len(sessions),perfect=sum(all(y['outputs'][v]['exact'] for y in part if y['source']['session']==key) for key in sessions))
                for act in ('wait','edit','none','both','append'):
                    pool=[x['outputs'][v] for x in part if x['source']['target'][0]==act]
                    s[act]=[sum(x['exact'] for x in pool),len(pool)]
            print(compact(s));stats.append(s)
    Path('order-results.jsonl').write_text(''.join(compact(x)+'\n' for x in items))
    Path('order-metrics.json').write_text(json.dumps(stats,indent=2))
if __name__=='__main__':
    if len(sys.argv)==1:prepare()
    else:merge()
