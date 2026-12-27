from assess_ab import *
from collections import defaultdict, Counter
def ratings(group):
    result=defaultdict(lambda:defaultdict(list))
    for judge in (0,1):
        p=P/(group+str(judge))
        meta=thaw(p.with_suffix('.gz'))
        seen=set()
        for row in p.with_suffix('.tsv').read_text().splitlines():
            if not row.strip():continue
            if group=='facts':
                name,codes,reason=row.split('\t',2)
                vals=codes.split()
                assert all(x in ('000','010','100','110','111') for x in vals),(name,codes)
            else:
                name,codes=row.split()
                vals=[int(x) for x in codes]
                assert all(x in (range(5) if group=='real' else range(2)) for x in vals)
            assert name not in seen
            seen.add(name)
            item,groups=meta[name]
            assert len(vals)==len(groups),(p.name,name,len(groups))
            for val,arms in zip(vals,groups):
                for v in arms:result[item][v].append(val)
        assert seen==set(meta)
    assert all(len(s)==2 for o in result.values() for s in o.values())
    return result
def real_report():
    scores=ratings('real')
    rows=thaw(P/'real.gz')
    assert len(rows)==len(scores)==59
    d={}
    for title,f in [('all',lambda r:True),('needs',lambda r:r['target']!='<WHYTAP_PASS>'),('clean',lambda r:r['target']=='<WHYTAP_PASS>'),('shortNeeds',lambda r:len(r['raw'].split())<20 and r['target']!='<WHYTAP_PASS>'),('long',lambda r:len(r['raw'].split())>=20)]:
        a=[(i,r,y) for i,r,y in rows if f(r)]
        z=d[title]={'n':len(a)}
        for v in ('prior','A','B'):
            s=[scores[i][v] for i,r,y in a]
            changed=[y[v]['text']!=r['raw'] for i,r,y in a]
            z[v]=dict(ready=sum(min(x)==4 for x in s),readyChanged=sum(min(x)==4 and b for x,b in zip(s,changed)),
                minorOrBetter=sum(min(x)>=3 for x in s),severe=sum(max(x)<=1 for x in s),
                unchanged=changed.count(False),agree=sum(x[0]==x[1] for x in s),bypass=sum(y[v]['action']=='pass' for i,r,y in a))
        for v1,v2 in [('A','B'),('prior','B'),('prior','A')]:
            z[v1+'-'+v2]=dict(ready=paired(*[[min(scores[i][v])==4 for i,r,y in a] for v in (v1,v2)]),
                severe=paired(*[[max(scores[i][v])<=1 for i,r,y in a] for v in (v1,v2)]),
                changedToReady=paired(*[[min(scores[i][v])==4 and y[v]['text']!=r['raw'] for i,r,y in a] for v in (v1,v2)]),
                identical=sum(y[v1]['text']==y[v2]['text'] for i,r,y in a),
                wins=sum(sum(scores[i][v2])>sum(scores[i][v1]) for i,r,y in a),losses=sum(sum(scores[i][v2])<sum(scores[i][v1]) for i,r,y in a))
    assert d['needs']['n']==42 and d['clean']['n']==17
    write('real_aggregates.json',d)
    for k in ['all','needs','shortNeeds','clean']:
        print(k,[(v,d[k][v]['ready'],d[k][v]['readyChanged'],d[k][v]['severe'],d[k][v]['unchanged']) for v in ('prior','A','B')])
def fact_report():
    marks=ratings('facts')
    scores={}
    for v in ARMS:
        passed=defaultdict(list)
        for r in load('long.jsonl'):
            i=r['case']['id']
            for name,check in [('delta',lambda s:s[0]=='1'),('others',lambda s:s[1]=='1'),('allFacts',lambda s:s[:2]=='11'),('ready',lambda s:s=='111')]:
                flags=[all(check(s) for s in marks[i+'-'+k][v]) for k in ('a','b')]
                passed[name].extend(flags)
                passed[name+'Both'].append(all(flags))
        scores[v]=passed
    lines('long_grades.jsonl',[dict(id=i,**v) for i,v in sorted(marks.items())])
    d={k:paired(scores['A'][k],scores['B'][k]) for k in scores['A']}
    write('long_metrics.json',d)
    print('facts',d)
def short_report():
    marks=ratings('quality')
    rows=load('test.jsonl')
    out={}
    for v in ARMS:
        passed=defaultdict(list)
        for r in rows:
            i=r['case']['id']
            ok=[r[v]['clean']['text']==r['case']['clean'] and r[v]['clean']['valid']]
            for k in ('dirty','plain'):
                t=i+'-'+k
                if t not in marks:
                    assert r[v][k]['valid'] and r[v][k]['text']==r['case']['clean']
                    flag=True
                else:flag=all(marks[t][v]) and r[v][k]['valid']
                ok.append(flag)
                passed[k].append(flag)
            passed['complete'].append(all(ok))
            passed[r['case']['kind']].append(all(ok))
        out[v]=passed
    lines('quality_grades.jsonl',[dict(id=i,**v) for i,v in sorted(marks.items())])
    d={k:paired(out['A'][k],out['B'][k]) for k in out['A']}
    write('quality_metrics.json',d)
    print('quality',d)
def old_vocab():
    rows=load('vocab.jsonl')
    d={}
    for v in ['prior','A','B']:
        terms=[r for r in rows if r['case']['use_term']]
        other=[r for r in rows if not r['case']['use_term']]
        d[v]=dict(positive=len(terms),negative=len(other),correct=sum(r['case']['use_term'] in r[v]['text'] for r in terms),
            unwanted=sum(any(t.casefold() in r[v]['text'].casefold() for t in r['case']['vocab']) for r in other))
    write('vocab_metrics.json',d)
    print('older vocab',d)
if __name__=='__main__':
    old_vocab();real_report();fact_report();short_report()

def unfamiliar():
    train=read('overlap.json')
    known=set(w for v in ['v3','v4'] for typ in ['inHint','inTarget'] for w in train[v]['test'][typ])
    rows=load('test.jsonl')
    groups={str(new):[r for r in rows if r['case']['kind']=='terms' and (r['case']['term'] not in known)==new] for new in (False,True)}
    assert len(groups['True'])==12
    data={name:dict(stat={a:sumbatch(t,a)[0] for a in ARMS},change=delta(t)) for name,t in groups.items()}
    for name,obj in data.items():print('unseen',name,[(a,obj['stat'][a]['dirty']['term'],obj['stat'][a]['plain']['term'],obj['stat'][a]['complete']) for a in ARMS])
    write('unfamiliar.json',data)
if __name__=='__main__':unfamiliar()
