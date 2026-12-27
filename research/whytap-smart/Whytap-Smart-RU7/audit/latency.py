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
            positions=collections.Counter(r[v]['order'][0] for r in rows))
        data[v]['positions']={str(k):n for k,n in data[v]['positions'].items()}
    for a,b in ['RT','RC','CT']:
        ratios=[y/x-1 for x,y in zip(times(a),times(b))]
        data[a+b]=dict(medianPct=100*median(ratios),totalPct=100*(sum(times(b))/sum(times(a))-1),slower=sum(c>0 for c in ratios))
    return dict(n=len(rows),**data)
def run(rows):
    groups={'allReal':lambda g:True,'needs':lambda g:g in ['short','long'],'realClean':lambda g:g=='clean','short':lambda g:g=='short','long':lambda g:g=='long'}
    return {name:summarize([r for r in rows if ok(r['group'])]) for name,ok in groups.items()}
