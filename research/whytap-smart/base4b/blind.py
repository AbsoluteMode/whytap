"""Group identical outputs per input before anonymization. Keep private responses out of the report."""
from bench import *
from random import Random
def build(job):
    rows,meta=loadgz(D/(job+'.key.gz'));by={r['idx']:r for r in rows}
    answers=loadgz(D/(job+'.scored.gz'))
    rng=Random(47174079)
    mapping={}
    groups=defaultdict(list)
    for i,r in by.items():
        if r['group'] not in ('real','fresh','structure'):continue
        chars=defaultdict(list)
        for x in answers:
            if x['idx']==i:chars[x['text']].append(x['variant'])
        cases=list(chars.items())
        rng.shuffle(cases)
        group='test' if r['group']=='structure' else 'sample'
        a={chr(65+j):text for j,(text,v) in enumerate(cases)}
        mapping[i]={chr(65+j):v for j,(text,v) in enumerate(cases)}
        groups[group].append(dict(input=r['raw'],check=r.get('check'),options=a,idx=i))
    ids={}
    for group,items in groups.items():
        rng.shuffle(items)
        for j,r in enumerate(items):
            name=group+str(j+1)
            ids[name]=r.pop('idx')
            r['case']=name
        (D/(job+'.'+group+'.private')).write_text(''.join(compact(r)+'\n' for r in items))
    savegz(D/(job+'.keyblind.gz'),[ids,mapping])
    print('cases',len(mapping),'choices',sum(map(len,mapping.values())))
def results(job,files):
    ids,mapping=loadgz(D/(job+'.keyblind.gz'))
    records={}
    for p in files:
        for l in Path(p).read_text().splitlines():
            if not l.strip():continue
            key,grades=l.strip().split()
            assert key not in records,key
            i=ids[key]
            assert len(grades)==len(mapping[i]) and set(grades)<=set('01234'),(key,grades,mapping[i].keys())
            records[key]={kind:int(g) for k,g in zip(mapping[i],grades) for kind in mapping[i][k]}
    assert set(records)==set(ids),set(ids)-set(records)
    return {ids[key]:z for key,z in records.items()}
if __name__=='__main__':
    if len(sys.argv)==2:build(sys.argv[1])
    else:
        job=sys.argv[1]
        scores=results(job,sys.argv[2:])
        savegz(D/(job+'.ratings.gz'),scores)
        rows,meta=loadgz(D/(job+'.key.gz'));by={r['idx']:r for r in rows}
        for n in ('real','changes','long','structure'):
            idx=[i for i in scores if {'real':by[i]['group'] in ('real','fresh'),'changes':by[i]['group'] in ('real','fresh') and by[i].get('target')!='<WHYTAP_PASS>','long':by[i]['group'] in ('real','fresh') and len(by[i]['raw'].split())>=20,'structure':by[i]['group']=='structure'}[n]]
            print(n,len(idx))
            for v in ['base','prompt','hint','both','tool']:
                a=[scores[i][v] for i in idx]
                print(v,'ready / usable / serious',a.count(4),sum(s>=3 for s in a),sum(s<=1 for s in a),'mean',round(st.mean(a),3),'wins,ties,losses',Counter((scores[i][v]>scores[i]['base'])-(scores[i][v]<scores[i]['base']) for i in idx))
