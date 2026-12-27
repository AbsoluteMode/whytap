"""Report diagnostic bounds and paired changes. Do not select production output with ratings."""
from bench import *
def summarize(job):
    refs,meta=loadgz(D/(job+'.key.gz'))
    refs={r['idx']:r for r in refs}
    source='conditional' if job=='smart2' else job
    scored={(x['idx'],x['variant']):x for x in loadgz(D/(source+'.scored.gz'))}
    g=json.loads(Path(job+'-grades.json').read_text())
    out={}
    for name in ['all','needs','long','structure']:
        def select(i):
            r=refs[i]
            if name=='structure':return r['group']=='structure'
            return r['group'] in ('real','fresh') and (name!='needs' or r['target']!='<WHYTAP_PASS>') and (name!='long' or len(r['raw'].split())>=20)
        pool=[i for i in g if select(i)]
        stats={'n':len(pool),'any_ready':sum(any(min(p)==4 for p in g[i].values()) for i in pool),
               'any_changed_ready':sum(any(min(p)==4 and scored[i,k]['changed'] for k,p in g[i].items()) for i in pool),
               'all_have_severe_flag':sum(all(min(p)<=1 for p in g[i].values()) for i in pool)}
        for v in g[pool[0]]:
            def score(i):return min(g[i][v])
            def base(i):return min(g[i]['base'])
            def ratio(i):return len(scored[i,v]['text'].split())/len(refs[i]['raw'].split())
            stats[v]=dict(different=sum(scored[i,v]['text']!=scored[i,'base']['text'] for i in pool),
                    better_to_ready=sum(score(i)==4>base(i) for i in pool),
                    lost_ready=sum(base(i)==4>score(i) for i in pool),
                    severe_resolved=sum(score(i)>1>=base(i) for i in pool),
                    severe_new=sum(base(i)>1>=score(i) for i in pool),
                    cut_third=sum(ratio(i)<=2/3 for i in pool),
                    cut_third_risk=sum(ratio(i)<=2/3 and score(i)<=1 for i in pool))
        out[name]=stats
    return out
if __name__=='__main__':
    paired={j:summarize(j) for j in ('smart1','smart2')}
    g,h=[json.loads(Path(j+'-grades.json').read_text()) for j in paired]
    assert set(g)==set(h)
    paired['retest']={}
    for n,pool in [('real',[i for i in g if i.startswith(('fresh-','real-'))]),('structure',[i for i in g if i[0]=='s'])]:
        b=[(min(g[i]['base']),min(h[i]['base'])) for i in pool]
        paired['retest'][n]=dict(n=len(b),same_ready=sum((a==4)==(b==4) for a,b in b),same_severe=sum((a<=1)==(b<=1) for a,b in b))
    Path('paired.json').write_text(json.dumps(paired,indent=2))
    for j in ['smart1','smart2']:
        print(j,compact(paired[j]['needs']))
    print(paired['retest'])
