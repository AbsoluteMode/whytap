"""Whytap Live Edit. Expand authored states and apply patch semantics independently of Swift."""
from pipeline import *
def parse_action(spec):
 if spec=='N':return ['none',[],'']
 k,s=spec.split(':',1)
 assert k in ('E','A','B'),'unknown'
 if k=='A':return ['append',[],PASS if s=='PASS' else s]
 p,suffix=s.split('::',1) if k=='B' else (s,'')
 changes=[q.split('=>',1) for q in p.split(';;')]
 assert changes and all(len(c)==2 and c[0] and c[0]!=c[1] for c in changes),'change'
 return ['both' if k=='B' else 'edit',changes,suffix]
def apply(old,speech,target):
 action,patches,addition=target
 assert action in {'edit','both','none','wait','append'}
 assert bool(patches)==(action in ['edit','both'])
 assert bool(addition)==(action in ['append','both'])
 assert not (action=='both' and addition==PASS)
 hits=[]
 for a,b in patches:
  j=old.find(a)
  assert a and j>=0 and j==old.rfind(a) and a!=b,('fragment',a)
  hits.append((j,j+len(a),b))
 out=old;end=len(out)
 for a,b,t in sorted(hits,reverse=True):
  assert b<=end,'overlap'
  out=out[:a]+t+out[b:];end=a
 assert out.strip() and out==out.strip(),'space'
 if addition:
  piece=speech if addition==PASS else addition
  assert piece.strip()==piece and piece,'addition'
  out+=('' if out[-1] in '([{«' or piece[0] in ',.!?;:…)]}»。，！？、' else ' ')+piece
 assert '  ' not in out and '=> ' not in out and not re.search(r' [.,?!]',out),'whitespace'
 return out
def session(domain,n,line):
 fields=[x.replace('\\n','\n') for x in line.split('|')]
 assert len(fields) in [6,8],('fields',len(fields))
 vc,prev,*ops=fields
 vocab=[w.strip() for w in vc.split(';') if w.strip()]
 assert len(set(w.casefold() for w in vocab))==len(vocab)<=8
 family=domain+'-'+str(n).zfill(3)
 hist=[];pc=None
 for j in range(0,len(ops),2):
  speech,code=ops[j:j+2]
  assert speech.strip()==speech and prev.strip()==prev and speech and prev
  assert speech.count('^')<=1
  fixed=speech.replace('^','')
  branch=[(fixed,parse_action(code))]
  if '^' in speech:
   wait=speech.split('^')[0].strip()
   assert wait and wait!=fixed and len(words(wait))>=2,'wait'
   branch.insert(0,(wait,['wait',[],'']))
  for txt,target in branch:
   # When the whole continuation is already verbatim, Smart expects the reserved marker.
   if target[0]=='append' and target[2]==txt:target[2]=PASS
   new=apply(prev,txt,target)
   idx=f'a8e-{family}-{len(hist)+1}'
   hist.append(dict(id=idx,session='a8e-'+family,domain=domain,task='edit',lang=language(domain),step=len(hist)+1,mode='smart',vocab=vocab,target=target,live=True,previous=prev,precedingCommand=pc,speech=txt,expected=new,origin='gpt-6.3-astra',split='test' if domain in ('media','edit_test') else 'train',replay=False))
  pc=fixed;prev=new
 return hist
def edit_source(path,review):
 checked={};p=path.stem
 text=path.read_text().splitlines()
 if review:
  rev=path.parent.parent/'check'/p
  rr=list(rows(rev.with_suffix('.jsonl')))
  assert list(map(int,rev.with_suffix('.done').read_text().split()))==[len(text),len(rr)],p
  checked={r['n']:r for r in rr}
  assert len(checked)==len(rr) and all(1<=n<=len(text) for n in checked)
 for j,line in enumerate(text,1):
  idx=f'{p}-{j:03d}'
  q=checked.get(j,{})
  if q.get('drop'):yield idx,[], 'review';continue
  try:
   arr=session(p,j,q.get('line',line))
   yield idx,arr,None
  except (ValueError,AssertionError,IndexError) as err:
   yield idx,[],str(err) or 'validation'
def editstats(rs):
 return dict(n=len(rs),sessions=len({r['session'] for r in rs}),actions=Counter(r['target'][0] for r in rs),domains=Counter(r['domain'] for r in rs),
  following=sum(r['precedingCommand'] is not None for r in rs),vocab=sum(bool(r['vocab']) for r in rs),passCount=sum(r['target'][2]==PASS for r in rs))

def compile_edit(files,ready=False,history=False):
 import itertools
 decisions={};groups={}
 for p in files:
  for k,arr,reason in edit_source(p,ready):
   if reason:decisions[k]=reason;continue
   groups[k]=arr
 if ready and (HERE/'edit_prune.json').exists():
  for k,why in read(HERE/'edit_prune.json').items():
   if k in groups:del groups[k];decisions[k]=why
 seen=set();seenfirst=set();held=set()
 if history:
  v4=Path(os.environ['V4'])
  prev3=next((v4.parent.parent.parent/'23').glob('*/Whytap-Qwen3.5-4B-v3/edit'))
  for root in (prev3,v4/'data/edit'):
   for split in ('train','test'):
    for r in rows(root/(split+'.jsonl')):
     seenfirst.add(norm(r['previous']));held.update(shingles(r['previous']));held.update(shingles(r['speech']))
  for r in json.loads(gzip.decompress((Path(os.environ['PRIV'])/'eval.key.gz').read_bytes())):
   if r['task']=='edit':
    seenfirst.add(norm(r['previous']));held.update(shingles(r['previous']));held.update(shingles(r['speech']))
 for k,g in sorted(groups.items(),key=lambda item:(item[1][0]['split']!='test',item[0])):
  first=norm(g[0]['previous'])
  h=set().union(*(shingles(r['previous']+' '+r['speech'])|shingles(r['expected']) for r in g))
  keys={(norm(r['previous']),norm(r['speech']),norm(r['precedingCommand'] or '')) for r in g}
  if len(keys)!=len(g) or first in seenfirst or keys&seen or h&held:
   decisions[k]='overlap';continue
  if g[0]['split']=='test':held.update(h)
  seenfirst.add(first);seen.update(keys)
 rs=[r for k,g in groups.items() if k not in decisions for r in g]
 got=swift([dict(r,answer=reply(r)) for r in rs],True)
 for r,z in zip(rs,got):
  if r['target'][0]!=z.get('action') or r['expected']!=z.get('text'):
   decisions[r['session'][4:]]='swift_'+str(r['step'])
 result=dict(checked=len(groups)+len([k for k in decisions if k not in groups]),excluded=decisions)
 for split in ('train','test'):
  a=[r for k,g in groups.items() if k not in decisions and g[0]['split']==split for r in g]
  result[split]=editstats(a)
  if ready:lines(HERE/f'work/data/edit/{split}.jsonl',a)
 if ready:write(HERE/'work/edit_stats.json',result)
 print(dump(result)[:2100])
if __name__=='__main__':
 ready='--final' in sys.argv
 files=[HERE/'edit'/(k+'.psv') for k in sys.argv[1:] if not k.startswith('-')] or sorted((HERE/'edit').glob('*.psv'))
 compile_edit(files,ready,ready)
