from stage import *
import subprocess,random,re,math,statistics
from collections import Counter,defaultdict
versions=['v3','v4']
PASS='<WHYTAP_PASS>'
def write(path,a):path.write_text(json.dumps(a,ensure_ascii=False,indent=2)+'\n')
def pack(o):return json.dumps(o,ensure_ascii=False,separators=(',',':'))
def lines(path,a):path.write_text(''.join(pack(r)+'\n' for r in a))
def read(p):return json.loads(p.read_text())
def personal(r):return r['group'] in ('real','fresh')
def getkey():
    a=thaw(P.parent/'eval.key.gz')+thaw(P/'hold.key.gz')
    assert len(a)==784 and len({r['idx'] for r in a})==len(a)
    return {r['idx']:r for r in a}
key=getkey()
def swift(rows):
    reply=subprocess.run([str(P/'replay'),'score'],input=pack(rows).encode(),stdout=subprocess.PIPE,check=True)
    values=[json.loads(i) for i in reply.stdout.splitlines()]
    assert len(values)==len(rows)
    return values
def combine(task):
    items=[]
    for group in ('legacy','hold'):
        for v in versions:
            ver='cycle'+v[1]
            if group=='legacy' and v=='v3':z=read(P.parent/'cycle3-new.private')[task+'-new']
            else:z=read(P/(ver+'-'+group+'-'+task+'.private'))
            assert len(z)=={'legacyedit':182,'legacysmart':191,'holdsmart':221,'holdedit':246}[group+task]
            items.extend(dict(r,model=v) for r in z)
    targets=[r for r in key.values() if r['task']=='smart' and r.get('target') and not personal(r)] if task=='smart' else []
    gold_outputs={r['idx']:z['text'] for r,z in zip(targets,swift([dict(r,answer=r['target']) for r in targets]))} if targets else {}
    answers=defaultdict(dict)
    for o,x in zip(items,swift([dict(key[x['id']],answer=x['answer']) for x in items])):
        i=o['id'];r=key[i];v=o['model'];c=o['condition']
        assert r['task']==task and v not in answers[i,c]
        valid=not o['truncated'] and x.get('action')!='rejected'
        y=x.get('text','')
        d=dict(reply=o['answer'],text=y,action=x['action'],valid=valid,truncated=o['truncated'])
        if task=='edit':
            d.update(exact=valid and x['action']==r['target'][0] and y==r['expected'],actionOK=valid and x['action']==r['target'][0],textOK=valid and y==r['expected'])
        else:
            target=r.get('target')
            gold=r['raw'] if target==PASS else target
            cleaned=r['raw'] if x.get('action')=='pass' else o['answer']
            d.update(exact=valid and y==gold_outputs.get(i,gold),changed=y!=r['raw'],keep=valid and y==r['raw'],modelKeep=valid and cleaned==r['raw'],literalBeforeFilter=valid and cleaned==gold)
        answers[i,c][v]=d
    assert all(list(a)==versions for a in answers.values())
    assert {i for i,c in answers if c=='on'}=={i for i,r in key.items() if r['task']==task}
    freeze(P/(task+'.scored.gz'),[[i,c,a] for (i,c),a in answers.items()])
    return answers
def scored(task):return {(i,c):a for i,c,a in thaw(P/(task+'.scored.gz'))}
def blind():
    x=scored('smart')
    core=[i for i,r in key.items() if r['task']=='smart' and r['group'] in ('real','fresh','structure','pilot')]
    other=[i for i,r in key.items() if r['task']=='smart' and i not in core]
    assert len(core)==111 and len(other)==245
    random.Random(5186).shuffle(other)
    bundles=[core,other[::2],other[1::2]]
    for batch,pool in enumerate(bundles):
        for judge in range(2):
            subset=pool.copy()
            rnd=random.Random(479637+2*batch+judge);rnd.shuffle(subset)
            rows=[];index={}
            for n,i in enumerate(subset):
                r=key[i];z=x[i,'on'];case=f'q{n+1}'
                options=defaultdict(list)
                for v in versions:options[z[v]['text'] if z[v]['valid'] else ''].append(v)
                vals=list(options.items());rnd.shuffle(vals)
                rows.append(dict(case=case,input=r['raw'],vocab=r.get('vocab',[]),options={chr(65+j):u for j,(u,vs) in enumerate(vals)}))
                index[case]=[i,[vs for u,vs in vals]]
            base='set'+str(batch)+str(judge)
            assert not (P/(base+'.tsv')).exists()
            lines(P/(base+'.private'),rows)
            freeze(P/(base+'.gz'),index)
            print(base,len(rows),sum(len(o['options']) for o in rows),sum(len(pack(o)) for o in rows))
def grades():
    scores=defaultdict(lambda:{'v3':[],'v4':[]})
    for b in range(3):
        for j in range(2):
            name=f'set{b}{j}'
            ids=thaw(P/(name+'.gz'))
            for line in (P/(name+'.tsv')).read_text().splitlines():
                if not line.strip():continue
                k,g=line.strip().split()
                i,m=ids.pop(k)
                assert len(m)==len(g) and set(g)<=set('01234'),(name,k,g)
                for c,vs in zip(g,m):
                    for v in vs:scores[i][v].append(int(c))
            assert not ids
    assert len(scores)==356 and all(len(z)==2 for a in scores.values() for z in a.values())
    return scores
def pairtest(dr):
    w=sum(r>0 for r in dr);l=sum(r<0 for r in dr)
    n=w+l
    p=min(1.,2.*sum(math.comb(n,i) for i in range(0,min(w,l)+1))/2**n)
    return dict(wins=w,ties=len(dr)-n,losses=l,sign_p=round(p,6))
def metric(ids,fn):
    d=dict(n=len(ids),**{v:sum(bool(fn(i,v)) for i in ids) for v in versions})
    d.update(pairtest([int(bool(fn(i,'v4')))-int(bool(fn(i,'v3'))) for i in ids]))
    return d
def edits():
    a=scored('edit');k={i:r for i,r in key.items() if r['task']=='edit'}
    out={}
    for group in ['all','corpus','live','transfer','vocab','legacy','paired','history','ru','corpus_ru','smart','fast','append','both','edit','wait','none']:
        def select(r):
            if group=='all':return True
            if group=='legacy':return r['group']!='corpus'
            if group=='history':return bool(r.get('precedingCommand'))
            if group=='paired':return bool(r.get('pair'))
            if group=='ru':return r['lang']=='ru'
            if group=='corpus_ru':return r['lang']=='ru' and r['group']=='corpus'
            return group in (r['group'],r['target'][0],r['mode'])
        ids=[i for i,r in k.items() if select(r)]
        z=out[group]={m:metric(ids,lambda i,v:a[i,'on'][v][m]) for m in ['valid','actionOK','textOK','exact','truncated']}
        for m in ('session','pair'):
            buckets=defaultdict(list)
            for i in ids:
                if k[i].get(m):buckets[(k[i]['group'],k[i][m])].append(i)
            if buckets and group in ('all','live','transfer','corpus','paired','legacy'):
                z[m]=metric(list(buckets),lambda j,v:all(a[i,'on'][v]['exact'] for i in buckets[j]))
        if group in ('all','corpus','live','transfer','vocab','edit','paired'):
            print('edit',group,z['exact'],z.get('session',z.get('pair')))
    return out
if __name__=='__main__':
    import sys
    t=sys.argv[1]
    combine(t)
    if t=='edit':write(P/'edits.json',edits())
    elif t=='smart':blind()
