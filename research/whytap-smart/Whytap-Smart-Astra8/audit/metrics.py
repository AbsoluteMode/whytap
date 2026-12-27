from common import *
import math
ARMS=list('RSMF')
def splitrows(part):return [r for r in load("cases.jsonl") if r['split']==part]
def aswords(s):return words(s.replace('ё','е').replace('Ё','Е'))
def vocab_insert(r,out):
    return [t for t in r['vocab'] if t!=r.get('term') and re.search(r'(?<!\w)'+re.escape(t)+r'(?!\w)',out,re.I) and not re.search(r'(?<!\w)'+re.escape(t)+r'(?!\w)',r['clean'],re.I)]
def grade(r,k,o):
    txt=o['text']
    valid=o['valid']
    want=r['clean']
    term=r.get('term')
    preserved=bool(not term or term in txt)
    exact=valid and txt==want
    kept=valid and txt==r[k]
    success=exact if k=='clean' else (valid and aswords(txt)==aswords(want) and preserved)
    return dict(ok=success,exact=exact,kept=kept,unwanted=vocab_insert(r,txt),term=(valid and preserved) if term else None)
def sumbatch(rows,arm):
    result=[]
    for r in rows:
        graded={k:grade(r['case'],k,r[arm][k]) for k in ('clean','dirty','plain')}
        result.append(dict(id=r['case']['id'],kind=r['case']['kind'],all=all(x['ok'] for x in graded.values()),all_exact=all(x['exact'] for x in graded.values()),**graded))
    out=dict(n=len(rows),complete=sum(x['all'] for x in result),exact=sum(x['all_exact'] for x in result),unwanted=sum(bool(x[k]['unwanted']) for x in result for k in ('clean','dirty','plain')))
    for k in ('clean','dirty','plain'):
        out[k]={m:sum(bool(x[k][m]) for x in result) for m in ['ok','kept','exact','term','unwanted']}
    return out,result
def summary(rows):
    by={}
    for arm in ARMS:
        report,detail=sumbatch(rows,arm)
        report['byKind']={k:sumbatch([x for x in rows if x['case']['kind']==k],arm)[0] for k in ('repeats','corrections','terms')}
        by[arm]=report
    return by
def paired(a,b):
    w=sum(not x and y for x,y in zip(a,b))
    l=sum(x and not y for x,y in zip(a,b))
    p=min(1.,2.*sum(math.comb(w+l,t) for t in range(min(w,l)+1))/2**(w+l))
    return dict(n=len(a),a=sum(a),b=sum(b),gained=w,lost=l,same=len(a)-w-l,signP=round(p,6))
def delta(rows,arms):
    a,b=[sumbatch(rows,arm)[1] for arm in arms]
    out={}
    for label,metric in [('complete',lambda x:x['all']),('exact',lambda x:x['all_exact']),('clean',lambda x:x['clean']['ok']),('dirty',lambda x:x['dirty']['ok']),('plain',lambda x:x['plain']['ok'])]:
        out[label]=paired(*[[metric(x) for x in t] for t in [a,b]])
    return out
