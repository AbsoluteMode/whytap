from readout import *
from collections import defaultdict
def scores(tag,parts=1):
 results=defaultdict(lambda:defaultdict(list))
 for voter in range(2):
  for part in range(parts):
   stem=tag+str(part)+str(voter)
   key=thaw(P/(stem+'.key.gz'))
   seen=set()
   for line in (P/(stem+'.tsv')).read_text().splitlines():
    if not line.strip():continue
    if tag=='long':
     ident,codes,reason=line.split('\t',2)
     vals=codes.split()
     assert all(len(v)==4 and v[:3] in ('000','100','010','110','111') and v[3] in '01' for v in vals),(ident,vals)
    else:
     ident,codes=line.split()
     vals=list(map(int,codes))
     assert all(0<=v<=4 for v in vals)
    assert ident not in seen
    seen.add(ident)
    i,opts=key[ident]
    assert len(vals)==len(opts),(stem,ident,len(opts))
    for grade,arms in zip(vals,opts):
     for a in arms:results[i][a].append(grade)
   assert seen==set(key),(stem,seen.symmetric_difference(key))
 assert all(len(x)==2 for opts in results.values() for x in opts.values())
 return results
def report(tag):
 import numpy as np
 raw=cases()
 grades=scores(tag,3 if tag=='fresh' else 1)
 if tag!='real':write(tag+'_scores.json',grades)
 arms='RF' if tag=='old' else 'RSMF'
 assert all(set(g)==set(arms) for g in grades.values())
 if tag=='long':
  flags=dict(facts=lambda g:all(x[:2]=='11' for x in g),delta=lambda g:all(x[0]=='1' for x in g),ready=lambda g:all(x[:3]=='111' for x in g),regrouped=lambda g:all(x[3]=='1' for x in g),regroupedWithFacts=lambda g:all(x[:2]=='11' and x[3]=='1' for x in g))
 else:
  flags=dict(ready=lambda g:min(g)==4,usable=lambda g:min(g)>=3,risk=lambda g:min(g)<=1,confirmed=lambda g:max(g)<=1,agree=lambda g:g[0]==g[1])
 groups={'all':list(grades)}
 if tag!='long':
  groups.update(needs=[i for i in grades if raw[i]['target']!=PASS],clean=[i for i in grades if raw[i]['target']==PASS])
 if tag=='fresh':
  for k in ['term','fix','long','keep']:
   groups[k]=[i for i in grades if raw[i]['kind']==k]
  groups['long_holdout']=[i for i in grades if raw[i]['stratum']=='long_holdout']
  groups['multiline']=[i for i in grades if '\n' in raw[i]['target']]
  groups['unseen_domain']=[i for i in grades if raw[i]['stratum']=='unseen_domain']
 if tag=='real':
  groups['20plus']=[i for i in grades if len(raw[i]['raw'].split())>=20]
  groups['shortNeeds']=[i for i in groups['needs'] if len(raw[i]['raw'].split())<20]
 stats={}
 for name,ii in groups.items():
  vals={a:{k:[fn(grades[i][a]) for i in ii] for k,fn in flags.items()} for a in arms}
  info={'n':len(ii)}
  for a in arms:info[a]={k:sum(x) for k,x in vals[a].items()}
  for a in arms[1:]:
   info['R'+a]={k:paired(vals['R'][k],vals[a][k]) for k in flags}
  if name=='all':
   families=defaultdict(list)
   for j,i in enumerate(ii):
    f=raw[i]['family'] if tag=='fresh' else raw[i]['id'] if tag=='long' else i
    families[f].append(j)
   if tag in ('fresh','long'):
    pairs=[js for js in families.values() if len(js)==2]
    info['pairs']={a:{k:sum(all(b[j] for j in js) for js in pairs) for k,b in vals[a].items()} for a in arms}
    info['npairs']=len(pairs)
   rng=np.random.default_rng(9613)
   ix=rng.integers(0,len(families),size=(10000,len(families)))
   denom=np.array([len(js) for js in families.values()])[ix].sum(axis=1)
   for k in flags:
    diff=np.array([sum(int(vals['F'][k][j])-int(vals['R'][k][j]) for j in js) for js in families.values()])
    info['RF'][k]['interval_pp']=np.round(np.percentile(diff[ix].sum(axis=1)/denom*100,[2.5,97.5]),2).tolist()
  stats[name]=info
 write(tag+'_summary.json',stats)
 print(tag,{a:stats['all'][a] for a in arms})
 print('RF',stats['all']['RF']['ready'])
if __name__=='__main__':
 for name in sys.argv[1:]:report(name)
