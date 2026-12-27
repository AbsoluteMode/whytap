from prepare import *
from difflib import SequenceMatcher
from statistics import median
domains=['music','bakery','shop','sport']
def overlap(text):
 w=words(text.replace("ё","е"))
 return {tuple(w[j:j+8]) for j in range(len(w)-7)}
def prior():
 a=load('heldout.jsonl')+historical()+load('train-T.jsonl')+load('reserve.jsonl')+load(D/'data/smart/train.jsonl')+load(D/'data/smart/test.jsonl')+load('cases.jsonl')+load(Path(os.environ['PRIOR'])/'smart/train.jsonl')
 ts=[r[k] for r in a for k in ('a','b','clean','dirty','plain','raw','target') if k in r and r[k]!=PASS]
 return set(map(simple,ts)),set().union(*(overlap(t) for t in ts))
def build():
 seen,spans=prior()
 checks=[];pairs=[];examples=[]
 for domain in domains:
  pool=load(f'next-{domain}.jsonl')
  assert len(pool)==12
  reviews=load('revision-'+domain+'.jsonl')
  changes={(r['line'],r['part']):r for r in reviews}
  assert len(changes)==len(reviews) and all(1<=n<=12 and part in ['a','b'] for n,part in changes)
  for n,row in enumerate(pool,1):
   idx=f'next-{domain}-{n:02d}'
   assert len(set(row['vocab']))==3 and row['delta'].strip()
   if any(r['target'] is None for (i,p),r in changes.items() if i==n):
    checks.append(dict(id=idx,rejected=True,causes=[c for (i,p),c in changes.items() if i==n]))
    continue
   for part in ('a','b'):
    z=row[part]
    if (n,part) in changes:
     edit=changes[n,part]
     checks.append(dict(id=idx,old=z['target'],**edit))
     z['target']=edit['target']
    assert z['target']!=z['raw'] and len(words(z['target']))>5
    assert not any(simple(t) in seen or overlap(t)&spans for t in [z['target'],z['raw']]),idx
   assert simple(row['a']['raw'])!=simple(row['b']['raw']) or row['a']['raw']!=row['b']['raw']
   if row['a']['target']==row['b']['target']:raise ValueError(idx)
   for part in ('a','b'):
    for t in row[part].values():
     seen.add(simple(t));spans.update(overlap(t))
    examples.append(dict(id=idx+'-'+part,task='smart',lang='ru',vocab=row['vocab'],**row[part]))
   pairs.append(dict(id=idx,**row))
 assert len({r['raw'] for r in examples})==2*len(pairs)
 ans=swift([dict(r,answer=r['target']) for r in examples])
 assert all(z.get('action')=='clean' for z in ans)
 ratios=[SequenceMatcher(None,words(r['a']['raw']),words(r['b']['raw'])).ratio() for r in pairs]
 stats=dict(original=48,kept=len(pairs),rejected=48-len(pairs),corrected=sum(not r.get('rejected') for r in checks),n=len(examples),medianLength=median(len(words(r['raw'])) for r in examples),minimumWordSimilarity=min(ratios),medianWordSimilarity=median(ratios),swiftUnchanged=sum(r['target']==z.get('text') for r,z in zip(examples,ans)),multiLine=sum('\n' in r['target'] for r in examples),withList=sum(bool(re.search(r'(?m)^\s*(?:[-*]|\d+[.)]) ',r['target'])) for r in examples))
 lines('pairs.jsonl',pairs);lines('next.jsonl',examples);lines('pairs_review.jsonl',checks);write('next_stats.json',stats)
 print(stats)
 for r,z in zip(examples,ans):
  if r['target']!=z.get('text'):print(r['id'])
if __name__=='__main__':build()
