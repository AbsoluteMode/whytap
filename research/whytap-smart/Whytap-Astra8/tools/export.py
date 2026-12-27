"""Produce compatible message JSONL, assistant-only labels and independent Swift replay."""
from session import *
import shutil
def render(ms):
 assert [m['role'] for m in ms]==['system','user']
 return ''.join('<|im_start|>'+m['role']+'\n'+m['content']+'<|im_end|>\n' for m in ms)+'<|im_start|>assistant\n<think>\n\n</think>\n\n'
def export(task,split,save=True,rs=None):
 from tokenizers import Tokenizer
 import tokenizers
 tok=Tokenizer.from_file(os.environ['TOK'])
 assert tok.encode('<|im_end|>',add_special_tokens=False).ids==[248046]
 if rs is None:rs=list(rows(HERE/'work/data'/task/(split+'.jsonl')))
 msgs=swift(rs)
 res=swift([dict(r,answer=reply(r)) for r in rs],True)
 examples=[];tokens=[];counts=[];msgids=set()
 for r,o,z in zip(rs,msgs,res,strict=True):
  if task=='smart':
   assert z['text']==outcome(r) and z['action']==('pass' if r['target']==PASS else 'clean'),r['id']
  else:
   assert z['text']==r['expected'] and z['action']==r['target'][0],r['id']
   assert r['live'] and apply(r['previous'],r['speech'],r['target'])==r['expected']
  ms=o['messages'];text=render(ms);answer=reply(r)
  p=tok.encode(text,add_special_tokens=False).ids
  y=tok.encode(answer,add_special_tokens=False).ids+[248046]
  assert p[-4:]==[248068,271,248069,271] and 248044 not in p+y and 248046 not in y[:-1]
  assert tok.decode(y[:-1],skip_special_tokens=False)==answer and len(y)>1
  assert len(p)+len(y)<=4096,(r['id'],len(p),len(y))
  assert text not in msgids,r['id']
  msgids.add(text)
  assert r['split']==split
  examples.append(dict(id=r['id'],split=split,messages=ms,target=answer))
  tokens.append([task+'-'+r['id'],p,y])
  counts.append(dict(id=r['id'],prompt=len(p),completion=len(y)))
 if save:
  d=HERE/'work/data'/task
  lines(d/(split+'.messages.jsonl'),examples)
  (d/(split+'.tokens.json.gz')).write_bytes(gzip.compress(dump(tokens).encode(),compresslevel=5,mtime=0))
  lines(d/(split+'.lengths.jsonl'),counts)
 output=dict(n=len(counts),tokenizerSHA=sha(os.environ['TOK']),version=tokenizers.__version__,prompt=sum(r['prompt'] for r in counts),completion=sum(r['completion'] for r in counts),maxLength=max(r['prompt']+r['completion'] for r in counts),maxCompletion=max(r['completion'] for r in counts))
 print(task,split,output,flush=True)
 return output
if __name__=='__main__':
 if 'draft' in sys.argv:
  samples=[r for p in sorted(Path('edit').glob('*.psv')) for i,g,f in edit_source(p,False) if not f for r in g if r['split']=='train']
  export('edit','train',False,samples)
  g=compile_smart(False)
  for split,rs,probe in channels(g):
   if rs:export('smart',split,False,rs)
 else:
  sizes={}
  for task in ['smart','edit']:
   sizes[task]={s:export(task,s) for s in ['train','test']}
  write(HERE/'work/token_stats.json',sizes)
