"""Package reviewed families, reserving an unseen domain and a separate dev split."""
from core import *
from history import compare
from pre import scan
from statistics import median
WORK=Path(__file__).resolve().parents[1]
DEST=Path(os.environ.get('D',WORK/'stage'/'rebuild'))
ALL={'craft','dev','learn','product','social','work'}
PHASES=('', '_deep', '_edge')
ORDER=995304
def sources(final=False):
 groups={};rejected={};audit={};issues=[]
 paths=sorted(Path('src').glob('*.psv'))
 if final: assert set(p.stem for p in paths)=={k+e for k in ALL for e in PHASES}
 for p in paths:
  name=p.stem; rv=Path('review')/name
  reviewed=rv.with_suffix('.done').is_file()
  if final:assert reviewed,name
  edits=list(rows(rv.with_suffix('.jsonl'))) if reviewed else []
  issues.extend(dict(file=name,**patch) for patch in edits)
  checks=list(scan(p,reviewed))
  audit[name]=dict(count=len(checks),sha=sha(p),reviewed=reviewed,edits=len(edits))
  if reviewed:audit[name]['review_sha']=sha(rv.with_suffix('.jsonl'))
  for n,g,f,e in checks:
   fam=f'{name}-{n:03d}'
   if not g:rejected[fam]='check_'+e if e else 'review'
   else:
    assert fam==g[0]['family'] and fam not in groups
    groups[fam]=g
 # Specific adjudication of borderline output. This is separate from the author/reviewer records.
 fixes=list(rows('curation.jsonl')) if Path('curation.jsonl').is_file() else []
 assert len(fixes)==len({f['id'] for f in fixes})
 cur=[]
 for f in fixes:
  i=f['id'];fam=i.removeprefix('a9-')[:-2]
  if fam not in groups:
   if final:raise ValueError(i)
   continue
  r=next(r for r in groups[fam] if r['id']==i)
  if f.get('drop'):
   rejected[fam]='adjudication'
   del groups[fam]
  else:
   for k in ('raw','vocab','target','kind'):
    if k in f:r[k]=f[k]
  cur.append(f)
 # Prior-screening uses exact normalized strings and every run of eight consecutive words.
 report=compare(groups)
 for k in ('earlier','duplicates','overlap'):
  for fam,v in report[k].items():
   rejected[fam]=k+' '+v;del groups[fam]
 return groups,dict(sources=audit,review=issues,curation=cur,dropped=rejected,history=report)
def partition(groups):
 bins=defaultdict(list)
 for i,g in groups.items():
  bins[(g[0]['domain'],g[0]['series'])].append(i)
 split={}
 for (domain,series),ii in sorted(bins.items()):
  ordered=sorted(ii,key=lambda x:key('A9-dev-'+x))
  quota=int(round(len(ii)*.08))
  for j,i in enumerate(ordered):
   label='test' if domain=='learn' else ('dev' if j<quota else 'train')
   split[i]=label
 flat=defaultdict(list)
 for i,g in groups.items():
  for r in g:flat[split[i]].append(dict(r,split=split[i],stratum={'dev':'seen_domains','test':'unseen_domain','train':'training'}[split[i]]))
 for k,rs in flat.items():
  rs.sort(key=lambda r:r['id'])
  random.Random(ORDER).shuffle(rs)
 return flat
def stats(rs):
 sizes=[len(words(r['raw'])) for r in rs]
 y=[outcome(r) for r in rs]
 families=defaultdict(list)
 for r in rs:families[r['family']].append(r)
 return dict(n=len(rs),families=len(families),pairs=sum(len(g)>1 for g in families.values()),
  different_action_pairs=sum(len(g)>1 and sum(r['target']==PASS for r in g)==1 for g in families.values()),
  kind=dict(Counter(r['kind'] for r in rs)),domain=dict(Counter(r['domain'] for r in rs)),series=dict(Counter(r['series'] for r in rs)),
  pass_count=sum(r['target']==PASS for r in rs),has_vocab=sum(bool(r['vocab']) for r in rs),
  multi=sum('\n' in z for z in y),lists=sum(bool(re.search(r'(?m)^(?:- |\d+[.)] )',z)) for z in y),
  minimum=min(sizes),median=median(sizes),maximum=max(sizes),short=sum(n<=8 for n in sizes),long=sum(n>=20 for n in sizes),over55=sum(n>55 for n in sizes),
  punctuated=sum(r['raw'][-1] in '!?….»' for r in rs),
  unique_inputs=len({norm(r['raw']) for r in rs}),unique_outputs=len({norm(z) for z in y}))
def batches(rs):
 fam=defaultdict(list)
 for r in rs:fam[r['family']].append(r)
 # Nested training subsets for cost-controlled comparisons. Don't split pairs or repeat examples.
 order=sorted(fam,key=lambda x:key('A9-pilot:'+x))
 parts=[];idx=[];sizes={};u={}
 for n in [512,1536,len(rs)]:
  if n>len(rs) or n in sizes:continue
  b=[]
  while len(parts)+len(b)<n:
   j=next(j for j,group in enumerate(order) if len(fam[group])<=n-len(parts)-len(b))
   name=order.pop(j)
   b.extend(fam[name])
  r=random.Random(ORDER+n);r.shuffle(b)
  parts.extend(b)
  sizes[n]=stats(parts)
  u[n]=[x['id'] for x in parts]
 return u,sizes
def compile_data(final):
 gs,a=sources(final)
 splits=partition(gs)
 flat=[r for g in gs.values() for r in g]
 meta=dict(smart={k:stats(x) for k,x in splits.items()},total=stats(flat),model='gpt-6.3-astra',
  protocol='Whytap Smart 2060, plain text, ru, no personal filters or translation',
  source_revision='99e2a83de6b236b87c3986e612ad0823213f5733',
  reviewed=sum(z['count'] for z in a['sources'].values() if z['reviewed']),
  authored=sum(z['count'] for z in a['sources'].values()),review_issues=len(a['review']),curated=len(a['curation']),
  excluded=len(a['dropped']))
 print('corpus',meta['total'])
 for name in ['train','dev','test']:
  info=meta['smart'][name]
  print(name,info['n'],info['families'],info['pairs'],info['pass_count'])
 print('rejected',meta['excluded'],list(a['dropped'].items())[:10])
 risk=[dict(id=r['id'],warnings=flags(r),raw=r['raw'],target=r['target']) for r in flat if flags(r)]
 lines('stage/check.jsonl',risk)
 lines('stage/working.jsonl',flat)
 write('stage/rejected.json',a['dropped'])
 write('stage/preview.json',meta)
 if not final:return
 assert meta['reviewed']==meta['authored'] and meta['total']['families']+meta['excluded']==meta['authored']
 assert not any(x.startswith('check_') for x in a['dropped'].values()),a['dropped']
 assert not any((x['raw']==x['target'] or (x['kind']=='pass')!=(x['target']==PASS)) for x in flat)
 from compare_tokens import export
 dest=DEST; aud=dest/'audit'; d=dest/'data/smart'
 tok={k:export(s,d,k,WORK/'stage/replay') for k,s in splits.items()}
 assert not any(t[key] for t in tok.values() for key in ('invalid','limits','different_ids'))
 meta['tokens']=tok
 ids,meta['subsets']=batches(splits['train'])
 write(d/'train.subsets.json',ids)
 write(aud/'summary.json',meta)
 write(aud/'source.json',a['sources'])
 write(aud/'history.json',a['history'])
 write(aud/'exclusions.json',a['dropped'])
 lines(aud/'review.jsonl',a['review'])
 lines(aud/'adjudication.jsonl',a['curation'])
 pairs=[]
 for family,g in sorted(gs.items()):
  if len(g)==2:pairs.append(dict(family=family,ids=[r['id'] for r in g],actions=['pass' if r['target']==PASS else 'clean' for r in g],domain=g[0]['domain'],series=g[0]['series']))
 lines(aud/'pairs.jsonl',pairs)
if __name__=='__main__':compile_data('--final' in sys.argv)
