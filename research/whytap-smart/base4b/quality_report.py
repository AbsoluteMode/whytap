"""Aggregate independent masked evaluations. Never publish source texts from dictation history."""
from bench import *
from blind import results

def collect(job,raters):
    rows,meta=loadgz(D/(job+'.key.gz'))
    refs={r['idx']:r for r in rows}
    answers=loadgz(D/(job+'.scored.gz'))
    lines={(x['idx'],x['variant']):x for x in answers}
    scores=[results(job,[p]) for p in raters]
    assert len(scores)>=2
    methods=sorted(scores[0][next(iter(scores[0]))])
    ids=sorted(scores[0])
    def values(i,v):
        return [s[i][v] for s in scores]
    def group(pred):
        return [i for i in ids if pred(refs[i])]
    sets={
        'all_real':group(lambda r:r['group'] in ('real','fresh')),
        'edit_required':group(lambda r:r['group'] in ('real','fresh') and r['target']!='<WHYTAP_PASS>'),
        'clean_real':group(lambda r:r['group'] in ('real','fresh') and r['target']=='<WHYTAP_PASS>'),
        'long_real':group(lambda r:r['group'] in ('real','fresh') and len(r['raw'].split())>=20),
        'structure':group(lambda r:r['group']=='structure'),
        'lists':group(lambda r:r.get('list') is True),
    }
    output={}
    for name,pool in sets.items():
        output[name]={}
        for v in methods:
            a=[values(i,v) for i in pool]
            b=[values(i,'base') for i in pool]
            comparison=[sum(x)-sum(y) for x,y in zip(a,b)]
            delta=dict(wins=sum(x>0 for x in comparison),ties=comparison.count(0),losses=sum(x<0 for x in comparison))
            counts=dict(n=len(pool),ready=sum(min(x)==4 for x in a),minor_or_ready=sum(min(x)>=3 for x in a),
                        changed_ready=sum(min(x)==4 and lines[i,v]['changed'] for x,i in zip(a,pool)),
                        any_severe=sum(min(x)<=1 for x in a),both_severe=sum(max(x)<=1 for x in a),
                        mean=round(st.mean([st.mean(x) for x in a]),3),agreement=sum(len(set(x))==1 for x in a),
                        per_rater_ready=[sum(s[i][v]==4 for i in pool) for s in scores],**delta)
            output[name][v]=counts
            print(name,v,counts['ready'],counts['minor_or_ready'],counts['any_severe'],counts['both_severe'],delta,counts['mean'],counts['per_rater_ready'])
    if job=='conditional':job='smart2'
    Path(job+'-quality.json').write_text(json.dumps(output,indent=2))
    clean={}
    for i in ids:
        clean[i]={v:values(i,v) for v in methods}
    Path(job+'-grades.json').write_text(json.dumps(clean,indent=1))
if __name__=='__main__':collect(sys.argv[1],sys.argv[2:])
