from common import *
from metrics import *
from statistics import median
import itertools
PASS='<WHYTAP_PASS>'
PRE=Path('../smart-ru7')
steps={'S':64,'M':192,'F':381}
sets=['fresh1','fresh2','plain','mixed','short','real']
def ref(arm):
 if arm=='R':return read(PRE/'train.json')['base']
 return read(P/('download-'+arm)/str(steps[arm])/'record.json')
def cases():
 data={}
 for r in load(D/'data/smart/test.jsonl')+load(D/'diagnostics/test.plain.jsonl'):
  data['smart-'+r['id']]=r
 for r in load(PRE/'heldout.jsonl'):
  data[r['id']]=dict(r,view='old')
 for r in load(PRE/'cases.jsonl'):
  for key in (['a','b'] if r['split']=='long' else ['clean','dirty','plain']):
   data[r['id']+'-'+key]=dict(r,raw=r[key],view=r['split'],variant=key,task='smart',lang='ru')
 for r in thaw(P.parent/'eval.key.gz'):
  if r['task']=='smart' and r['group'] in ('real','fresh'):data[r['idx']]=dict(r,view='real')
 assert len(data)==785
 return data
def results(a,g):
 path=(P.parent/'ru7' if a=='R' and g in ('mixed','short') else P)/(a+'-'+g+'.json')
 if not path.exists():return None
 d=read(path)
 assert d['gpu']=='NVIDIA L4' and d['precision']=='BF16' and d['records']=={a:ref(a)}
 t=thaw(P/(g+'.tok'))
 assert [(o['id'],o['inputN']) for o in d['answers']]==[(i,len(q)) for i,q in t]
 assert all(o['arm']==a for o in d['answers'])
 return d['answers']
def decode(a,g,src):
 data=results(a,g)
 if data==None:return {}
 name=P/(a+'-'+g+'.cache.gz')
 if name.exists():return thaw(name)
 outs={}
 for row,res in zip(data,swift([dict(src[o['id']],answer=o['answer']) for o in data]),strict=True):
  i=row['id'];r=src[i]
  ok=res['action']!='rejected' and not row['truncated']
  txt=res.get('text','') if ok else ''
  outs[i]=dict(text=txt,reply=row['answer'],action=res['action'],tokens=row['outputN'],valid=ok,changed=txt!=r['raw'],truncated=row['truncated'],ms=row['ms'])
 freeze(name,outs)
 return outs
def collect(groups=sets,arms=ARMS):
 data=cases()
 out={a:{} for a in arms}
 for a,g in itertools.product(arms,groups):out[a].update(decode(a,g,data))
 return data,out
def calc(data,out):
 def m(i):
  r=data[i];o=out[i]
  x=r['raw'];t=r['target'];y=o['text'];keep=t==PASS
  if keep:t=x
  check=r['kind']=='term' if 'kind' in r else False
  terms=[w for w in r['vocab'] if w in t and w not in x]
  if check:assert len(terms)==1
  def present(w,z):return bool(re.search(r'(?<!\w)'+re.escape(w)+r'(?!\w)',z,re.I))
  extras=[w for w in r['vocab'] if not present(w,t) and not present(w,x) and present(w,y)]
  return dict(exact=y==t,words=aswords(y)==aswords(t),valid=o['valid'],unchanged=y==x,
         passed=o['action']=='pass',extra=bool(extras),term=check and terms[0] in y,
         structured='\n' in t,layout='\n' in y,truncated=o['truncated'])
 def report(ixs):
  a=[m(i) for i in ixs]
  return dict(n=len(a),**{k:sum(z[k] for z in a) for k in a[0]}) if a else {}
 def ids(tag):return [i for i,r in data.items() if r['view']==tag and i in out]
 au=ids('authored')
 primary={}
 if len(au)==273:
  groups=collections.defaultdict(list)
  for i in au:groups[data[i]['family']].append(i)
  pairs=[v for v in groups.values() if len(v)==2]
  primary.update(authored=report(au),dirty=report([i for i in au if data[i]['target']!=PASS]),pairs=len(pairs),
   pairsExact=sum(all(m(i)['exact'] for i in pair) for pair in pairs),pairsWords=sum(all(m(i)['words'] for i in pair) for pair in pairs),
   collapsed=sum(len(set(simple(out[i]['text']) for i in pair))==1 for pair in pairs),
   replay=report(ids('clean_replay')),multiline=report([i for i in au if m(i)['structured']]),
   kind={k:report([i for i in au if data[i]['kind']==k]) for k in ['term','keep','long','fix','pass']},
   stratum={k:report([i for i in au if data[i]['stratum']==k]) for k in ['unseen_domain','long_holdout']})
  if ids('diagnostic_plain'):
   matched=['smart-'+data[i]['source_id'] for i in ids('diagnostic_plain')]
   primary.update(plain=report(ids('diagnostic_plain')),punctuated=report(matched))
 if ids('real'):
  ix=ids('real')
  primary['real']={key:report([i for i in ix if (data[i]['target']==PASS)==b]) for key,b in [('clean',True),('dirty',False)]}
  primary['real']['medianSeconds']=round(median(out[i]['ms'] for i in ix)/1000,3)
 if ids('test'):
  rs=[dict(case=r,X={k:out[r['id']+'-'+k] for k in ('clean','dirty','plain')}) for r in load(PRE/'cases.jsonl') if r['split']=='test']
  primary['triples']=sumbatch(rs,'X')[0]
 if ids('old'):
  primary['old']=report(ids('old'))
 primary['all']=dict(n=len(out),invalid=sum(not o['valid'] for o in out.values()),truncated=sum(o['truncated'] for o in out.values()))
 return primary
if __name__=='__main__':
 data,out=collect()
 stats={}
 for a,t in out.items():
  info=calc(data,t)
  print(a,info['all'],info.get('authored',{}).get('exact'),info.get('dirty',{}).get('passed'),info.get('kind',{}).get('pass',{}).get('unchanged'),info.get('real',{}).get('dirty',{}).get('passed'),info.get('triples',{}).get('complete'))
  stats[a]=info
 if 'real' in stats['R']:
  prev=thaw(P.parent/'ru7/real.gz')
  stats['R']['real']['sameBefore']=sum(out['R'][i]['text']==by['R']['text'] for i,r,by in prev)
  print('same before',stats['R']['real']['sameBefore'])
 write('auto.json',stats)
 if all(len(t)==785 for t in out.values()):
  lines('synthetic.jsonl',[dict(id=i,case=r,models={a:t[i] for a,t in out.items()}) for i,r in data.items() if r['view']!='real'])
