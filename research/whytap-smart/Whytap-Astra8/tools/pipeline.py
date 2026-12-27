"""Compile reviewed Smart dictations and a separately identified set of clean controls."""
from corpus import *
from history import phrases,shingles,texts
from statistics import mean,median
import difflib
HOLD={'field','radio','harbor','en_stage'}
def splitof(k):
 return 'test' if k in HOLD else 'train'
def swift(xs,score=False,exe=HERE/'work/replay'):
 out=[]
 for j in range(0,len(xs),128):
  arr=xs[j:j+128];p=subprocess.run([str(exe)]+(['score'] if score else []),input=dump(arr).encode(),stdout=subprocess.PIPE,check=True)
  items=list(map(json.loads,p.stdout.splitlines()));assert len(items)==len(arr)
  out.extend(items)
 return out
def reply(r):
 return r['target'] if r['task']=='smart' else dump(r['target'])
def parse_smart(ready=True):
 out={};flags={};decisions={}
 for p in sorted((HERE/'src').glob('*.psv')):
  rv=HERE/'review'/(p.stem+'.done')
  if not rv.is_file():
   if ready:raise ValueError('needs review '+str(p))
   continue
  for i,g,a in getsource(p,True):
   if a:flags[i]=a
   if set(a)&BLOCK:decisions[i]='+'.join(sorted(set(a)&BLOCK));continue
   long_hold=p.stem in {'studio','house','dialogue','routes','local'} and min(len(words(x['raw'])) for x in g)>=40
   split='test' if long_hold else splitof(p.stem)
   stratum='long_holdout' if long_hold else 'unseen_domain' if split=='test' else 'training'
   out[i]=[dict(r,origin='gpt-6.3-astra',split=split,stratum=stratum,replay=False) for r in g]
 if (HERE/'prune.json').exists():
  for i,why in read(HERE/'prune.json').items():
   if i in out:del out[i];decisions[i]=why
 return out,flags,decisions
def check_valid(out,prior,decisions):
 exact,grams=prior
 seen=set();ngram=defaultdict(set)
 for i,arr in sorted(out.items(),key=lambda z:(z[1][0]['split']!='test',z[0])):
  t,h=phrases(texts(arr));label=arr[0]['split']
  if t&exact or h&grams:decisions[i]='previous_overlap';continue
  if seen&t:decisions[i]='normalized_duplicate';continue
  if label=='train' and h&ngram['test']:decisions[i]='heldout_overlap';continue
  if len({r['raw'] for r in arr})!=len(arr):decisions[i]='duplicate';continue
  seen.update(t);ngram[label].update(h)
 shortlist=[r for i,a in out.items() if i not in decisions for r in a]
 results=swift([dict(r,answer=r['target']) for r in shortlist],True)
 for r,z in zip(shortlist,results):
  if z.get('text')!=outcome(r) or z.get('action')!=('pass' if r['target']==PASS else 'clean'):
   decisions[r['family']]='swift'
 return {i:g for i,g in out.items() if i not in decisions}
def near_duplicates(families):
 idx=defaultdict(set);old={};ret=[]
 for i,rs in sorted(families.items()):
  s=norm(rs[0]['raw']);h=shingles(s,3)
  if not h:continue
  for j in set().union(*(idx[t] for t in h)):
   x,g=old[j]
   if len(g&h)<min(len(g),len(h))*.4:continue
   score=difflib.SequenceMatcher(None,s,x,autojunk=False).ratio()
   if score>.81:ret.append([i,j,round(score,3)])
  old[i]=(s,h)
  for t in h:idx[t].add(i)
 return sorted(ret)
def paired_clean(groups,share=.24,seed=74211):
 """Use the target as a clean input only for a subset."""
 rng=random.Random(seed)
 dirty=[r for g in groups.values() for r in g]
 totalpass=sum(r['target']==PASS for r in dirty)
 requested=round((len(dirty)*share-totalpass)/(1-share))
 used={r['raw'] for r in dirty};candidates=[]
 for i,group in sorted(groups.items()):
  if group[0]['target']==PASS:continue
  choice=[r for r in group if r['target'] not in used and r['target'][-1] in '.!?…»”' and len(words(r['target']))>=4 and not re.search(r'(^|\s)(?:э-э|эм-м|ну, ну|то есть то есть)\b',r['target'],re.I)]
  if not choice:continue
  r=rng.choice(choice)
  candidates.append(dict(r,id=r['id']+'-ready',kind='pass',view='clean_replay',raw=r['target'],target=PASS,source_id=r['id']))
 rng.shuffle(candidates)
 new=[]
 for r in candidates:
  if len(new)>=requested:break
  if r['raw'] not in used:new.append(r);used.add(r['raw'])
 return new
def probes(groups):
 """Optional diagnostic only. Avoid possible loss of quoted content and paired meaning."""
 probes=[];used={r['raw'] for g in groups.values() for r in g}
 for i,g in sorted(groups.items()):
  if len({norm(r['raw']) for r in g})!=len(g):continue
  for r in g:
   x=r['raw'];z=r['target']
   if z==PASS or len(words(x))<5 or len(words(x))>50:continue
   if re.search(r'[\d@<>/«»"”“‘’:\u0060();…\n]|[a-zA-Z]\.',x) or re.search(r'\w[.,]\w',x):continue
   if not x[-1] in '?.!' or x.count('?')+x.count('!')+x.count('.')>1:continue
   if x.endswith('?')!=z.endswith('?'):continue
   if re.search(r'(?i)\b(?:помиловать|казнить|дословно|запятую|цитата|написано|уточняю|вместо)\b',x):continue
   y=' '.join(re.sub(r'[.,!?]',' ',x).lower().split())
   if y==x or norm(x)!=norm(y) or y in used:continue
   used.add(y)
   probes.append(dict(r,id=r['id']+'-plain',raw=y,view='diagnostic_plain',source_id=r['id']))
 return probes
def distribution(rs):
 n=len(rs)
 if not n:return {'n':0}
 sizes=[len(words(x['raw'])) for x in rs]
 return dict(n=n,families=len({r['family'] for r in rs}),byDomain=Counter(r['domain'] for r in rs),language=Counter(r['lang'] for r in rs),
  strata=Counter(r['stratum'] for r in rs),byKind=Counter(r['kind'] for r in rs),byView=Counter(r['view'] for r in rs),passCount=sum(r['target']==PASS for r in rs),
  vocab=sum(bool(r['vocab']) for r in rs),question=sum(r['raw'].endswith('?') for r in rs),lastPunctuation=sum(r['raw'].endswith(tuple('.!?…»”')) for r in rs),
  multiLine=sum('\n' in r['target'] for r in rs),lists=sum(bool(re.search(r'(?m)^(?:- |\d+\. )',r['target'])) for r in rs),
  length=dict(median=median(sizes),max=max(sizes),long40=sum(n>=40 for n in sizes),long60=sum(n>=60 for n in sizes)))
def channels(groups):
 for split in ('train','test'):
  batch={i:g for i,g in groups.items() if g[0]['split']==split}
  primary=[r for g in batch.values() for r in g]
  corpus=primary+paired_clean(batch)
  random.Random(4001).shuffle(corpus)
  yield split,corpus,probes(batch)
def compile_smart(ready=True):
 from history import load_previous
 p,c=load_previous()
 src,flags,decisions=parse_smart(ready)
 groups=check_valid(src,p,decisions)
 stats={'previousSets':c,'reviewed':len(groups)+len(decisions),'accepted':len(groups),'excluded':decisions,'flags':Counter(f for fs in flags.values() for f in fs),'near':near_duplicates(groups)}
 stats['pairs']=sum(len(g)==2 for g in groups.values())
 stats['authored']=distribution([r for g in groups.values() for r in g])
 for k,rs,d in channels(groups):
  stats[k]=distribution(rs);stats[k+'Diagnostics']=len(d)
  if ready:
   lines(HERE/f'work/data/smart/{k}.jsonl',rs)
   lines(HERE/f'work/diagnostics/{k}.plain.jsonl',d)
 write(HERE/'work/smart_stats.json',stats)
 write(HERE/'work/smart_flags.json',flags)
 print('reviewed, kept, pairs, near:',stats['reviewed'],stats['accepted'],stats['pairs'],len(stats['near']),'dropped:',Counter(decisions.values()))
 print(stats['authored']);print('train/test',stats['train']['n'],stats['test']['n'])
 return groups
if __name__=='__main__':compile_smart('--draft' not in sys.argv)
