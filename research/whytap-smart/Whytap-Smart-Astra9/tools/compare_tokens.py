"""Validate tokenization and answer replay on real files. No weight loading."""
from core import *
from tokenizers import Tokenizer
import tokenizers
from statistics import median
def export(data,dest,stem,exe,save=True):
 t=Tokenizer.from_file('stage/tokenizer.json')
 off=Tokenizer.from_file('stage/official.json')
 assert sha('stage/tokenizer.json')==TOKSHA
 assert t.encode('<|im_end|>',add_special_tokens=False).ids==[248046]
 n=len(data);count=0;stats=[]
 mismatch=[];bad=[];bound=[];prompts=set()
 import contextlib
 with contextlib.ExitStack() as stack:
  if save:
   dest.mkdir(parents=True,exist_ok=True)
   f=stack.enter_context(gzip.open(dest/(stem+'.messages.jsonl.gz'),'wt',encoding='utf-8'))
   tokout=stack.enter_context(gzip.open(dest/(stem+'.tokens.json.gz'),'wt',compresslevel=4))
   tokout.write('[')
  for start in range(0,n,64):
   batch=data[start:start+64]
   msgs=swift(exe,batch)
   ans=swift(exe,[dict(r,answer=r['target']) for r in batch],True)
   rendered=[render(m['messages']) for m in msgs]
   ys=[r['target'] for r in batch]
   first=t.encode_batch(rendered+ys,add_special_tokens=False)
   other=off.encode_batch(rendered+ys,add_special_tokens=False)
   for j,(r,m,q) in enumerate(zip(batch,msgs,ans,strict=True)):
    i=r['id']
    if q.get('text')!=outcome(r) or q['action']!=('pass' if r['target']==PASS else 'clean'):bad.append(i)
    p=first[j].ids
    y=first[j+len(batch)].ids+[248046]
    if p!=other[j].ids or y[:-1]!=other[j+len(batch)].ids:mismatch.append(i)
    if not (p[-4:]==[248068,271,248069,271] and 248044 not in p+y and 248046 not in y[:-1] and t.decode(y[:-1],skip_special_tokens=False)==r['target'] and len(p)+len(y)<=4096 and len(y)<=240):bound.append(i)
    assert key(rendered[j]) not in prompts,i
    prompts.add(key(rendered[j]))
    if save:
     f.write(dump(dict(id=i,messages=m['messages'],target=r['target'],split=stem))+'\n')
     tokout.write((',' if count else '')+dump(['smart-'+i,p,y]))
    stats.append(dict(id=i,prompt=len(p),completion=len(y)))
    count+=1
  if save:tokout.write(']')
 assert count==n==len(prompts)
 if save:
  lines(dest/(stem+'.lengths.jsonl'),stats)
  lines(dest/(stem+'.jsonl'),data)
 info=dict(n=n,invalid=bad,different_ids=mismatch,limits=bound,prompt=sum(x['prompt'] for x in stats),completion=sum(x['completion'] for x in stats),maxLength=max(x['prompt']+x['completion'] for x in stats),maxAnswer=max(x['completion'] for x in stats),version=tokenizers.__version__,tokenizerSHA=TOKSHA,officialSHA=sha('stage/official.json'))
 print(stem,n,'swift',len(bad),bad[:7],'tokenizers',len(mismatch),mismatch[:5],'limits',len(bound),bound[:5],info['maxLength'],info['maxAnswer'],flush=True)
 return info
if __name__=='__main__':
 from pre import scan
 allrows=[]
 for p in Path('src').glob('*.psv'):
  for n,g,fl,err in scan(p,(Path('review')/(p.stem+'.done')).exists()):allrows+=g
 info=export(allrows,None,'test-run','stage/replay',False)
 write('stage/pretoken.json',info)
