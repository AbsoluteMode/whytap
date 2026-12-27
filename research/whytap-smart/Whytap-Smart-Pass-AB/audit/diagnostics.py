from reports import *
from latency import run
from statistics import median,mean
def diagnostics():
    rows=load('test.jsonl')
    ready=load('long_clean.jsonl')
    long=load('long.jsonl')
    real=thaw(P/'real.gz')
    allout={}
    for v in ARMS:
        short=[z[v][k] for z in rows for k in ('clean','dirty','plain')]
        lengthy=[z[v][k] for z in long for k in ('a','b')]
        inp=[x[v] for i,r,x in real]
        allrows=short+lengthy+inp+[z[v] for z in ready]
        assert len(allrows)==283
        qs=[z for z in rows if z['case']['clean'].endswith('?')]
        z=allout[v]=dict(count=len(allrows),rejected=sum(not x['valid'] for x in allrows),truncated=sum(x['truncated'] for x in allrows),
            marker=sum(x['action']=='pass' for x in allrows),questionCount=len(qs),
            questions={k:sum(r[v][k]['text'].endswith('?') for r in qs) for k in ['plain','dirty']})
        for part,x in [('real',inp),('short',short),('long',lengthy),('cleanLong',[z[v] for z in ready])]:
            z[part]=dict(n=len(x),invalid=sum(not a['valid'] for a in x),meanTokens=round(mean(a['tokens'] for a in x),2),unchanged=sum(not a['changed'] for a in x),passCount=sum(a['action']=='pass' for a in x))
        for kind in ['terms','repeats','corrections']:
            subset=[a for a in rows if a['case']['kind']==kind]
            z[kind]={k:dict(n=len(subset),kept=sum(not r[v][k]['changed'] for r in subset),passCount=sum(r[v][k]['action']=='pass' for r in subset)) for k in ('clean','dirty','plain')}
    print('output markers',[(v,x['marker'],x['rejected'],x['truncated']) for v,x in allout.items()])
    write('diagnostics.json',allout)
if __name__=='__main__':diagnostics()
