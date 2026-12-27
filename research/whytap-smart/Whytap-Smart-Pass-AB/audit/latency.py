from metrics import *
from statistics import median,mean
def summarize(rows):
    assert len(rows)>0
    data={}
    def times(v):return [mean(r[v]['ms']) for r in rows]
    def percentile(t):
        values=sorted(t)
        return values[math.ceil(0.90*len(t))-1]
    for v in ARMS:
        t=times(v)
        data[v]=dict(p50=median(t),p90=percentile(t),avg=mean(t),
            tokens=mean(mean(r[v]['tokens']) for r in rows),
            same=sum(r[v]['stable'] for r in rows),marker=sum(r[v]['marker'] for r in rows),
            first=median([r[v]['ms'][r[v]['order'].index(0)] for r in rows]),
            second=median([r[v]['ms'][r[v]['order'].index(1)] for r in rows]))
    changes=[b-a for a,b in zip(times('A'),times('B'))]
    ratios=[b/a-1 for a,b in zip(times('A'),times('B'))]
    return dict(n=len(rows),medianDelta=median(changes),meanDelta=mean(changes),medianPct=100*median(ratios),
         totalPct=100*(sum(times('B'))/sum(times('A'))-1),slower=sum(c>0 for c in changes),**data)
def run(rows):
    groups={'allReal':lambda g:g!='ready','needs':lambda g:g in ['short','long'],'realClean':lambda g:g=='clean','short':lambda g:g=='short','long':lambda g:g=='long','longClean':lambda g:g=='ready'}
    out={name:summarize([r for r in rows if ok(r['group'])]) for name,ok in groups.items()}
    for name in ['marker','noMarker']:
        subset=[r for r in rows if r['group']!='ready' and r['A']['marker']==(name=='marker')]
        if subset:out[name]=summarize(subset)
    return out
