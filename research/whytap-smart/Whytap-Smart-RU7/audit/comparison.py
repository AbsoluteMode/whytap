from reports import *
from prepare import PASS,PRE,SIX
def compare():
 orig=load(P/'diagnosis.private')
 data=thaw(P/'real.gz')
 scores=ratings('real')
 a,b=[dict(x.split() for x in (P/f'tax{j}.tsv').read_text().splitlines()) for j in (0,1)]
 mapping={r['raw']:r for r in orig}
 assert len(mapping)==len(scores)==len(data)==59
 def category(r):
    n=str(mapping[r['raw']]['n'])
    return a[n] if a[n]==b[n] else 'disagreed'
 diag={}
 for k in sorted(set(category(r) for i,r,y in data)):
    rows=[(i,r,y) for i,r,y in data if category(r)==k]
    diag[k]=dict(n=len(rows))
    for v in ARMS:
       s=[scores[i][v] for i,r,y in rows]
       diag[k][v]=dict(ready=sum(min(z)==4 for z in s),bothSevere=sum(max(z)<=1 for z in s),anySevere=sum(min(z)<=1 for z in s),
          sameAsR=sum(y['R']['text']==y[v]['text'] for i,r,y in rows))
 base=[(mapping[r['raw']]['grade'],scores[i]['R']) for i,r,y in data if mapping[r['raw']]['output']==y['R']['text']]
 d=dict(categories=diag,baseSameText=len(base),oldVsNewJudges=paired([min(x)==4 for x,y in base],[min(y)==4 for x,y in base]))
 for group,ks in [('test',['dirty','clean','plain']),('long',['a','b'])]:
    old={r['case']['id']:r for r in load(PRE/(group+'.jsonl'))}
    d[group+'SameText']=sum(old[z['case']['id']]['A'][k]['text']==z['R'][k]['text'] for z in load(group+'.jsonl') for k in ks)
 d['longFormat']={}
 marks=ratings('facts')
 for v in ARMS:
    arr=[(z['case']['id']+'-'+k,z[v][k]['text']) for z in load('long.jsonl') for k in ('a','b')]
    d['longFormat'][v]=dict(paragraphs=sum('\n\n' in t for i,t in arr),lists=sum(bool(re.search(r'(?m)^\s*(?:[-*]|\d+\.) ',t)) for i,t in arr),bothMissingFacts=sum(all(z[:2]!='11' for z in marks[i][v]) for i,t in arr))
 for group in ('real','held'):
    marks=ratings(group)
    rows=thaw(P/(group+'.gz'))
    d[group+'PerJudge']={v:[sum(m[v][j]==4 for m in marks.values()) for j in [0,1]] for v in ARMS}
    d[group+'IdenticalAll']=sum(len({y[v]['text'] for v in ARMS})==1 for i,r,y in rows)
    d[group+'Unique']=sum(len({y[v]['text'] for v in ARMS}) for i,r,y in rows)
    d[group+'CleanVerbatim']={v:sum(r['target']==PASS and not y[v]['changed'] for i,r,y in rows) for v in ARMS}
 write('comparison.json',d)
 print(pack({k:v for k,v in d.items() if k!='categories'}))
if __name__=='__main__':compare()
