from prepare import *
def keys(r):return {'long':['a','b'],'test':['clean','dirty','plain']}[r['split']]
def fixtures(pool):
 return {r['id']+'-'+k:dict(idx=r['id']+'-'+k,task='smart',lang='ru',raw=r[k],vocab=r['vocab'],condition=k,split=r['split']) for r in pool for k in keys(r)}
def fresh():return [dict(r,idx=r['id'],split='held') for r in load('heldout.jsonl')]
def prepare():
 pool=[r for r in load(PRE/'cases.jsonl') if r['split'] in ('test','long')]
 lines('cases.jsonl',pool)
 fs=fixtures(pool)
 hist=historical()
 held=fresh()
 assert len(fs)==212 and len(hist)==59 and len(held)==72
 allrows=list(fs.values())+hist+held
 ms=[x['messages'] for x in swift(allrows)]
 a=encode(ms)
 toks={r['idx']:[r['idx'],x] for r,x in zip(allrows,a)}
 history={z[0]:z[-1] for z in thaw(FIVE/'archive.tok')}
 assert all(toks[r['idx']][1]==history[r['idx']] for r in hist)
 for split in ('test','long'):
  old=thaw(SIX/(split+'.tok'))
  assert all(toks[i]==[i,q] for i,q,_ in old)
  if split=='test':freeze(P/'short.tok',[toks[i] for i,q,b in old])
  else:freeze(P/'mixed.tok',sorted([toks[r['idx']] for r in held],key=lambda z:len(z[1]))+[toks[i] for i,q,b in old])
 shards=[[] for _ in range(4)]
 for label in (True,False):
  chunk=sorted((r for r in hist if (r['target']==PASS)==label),key=lambda r:-len(r['raw'].split()))
  for j,r in enumerate(chunk):
   shards[j%4 if j//4%2==0 else 3-j%4].append(toks[r['idx']])
 for j,shard in enumerate(shards):
  random.Random(5354+j).shuffle(shard)
  freeze(P/('speed%d.tok'%j),shard)
 assert len(set(z[0] for shard in shards for z in shard))==59
 freeze(P/'warm.tok',toks['terms0-dirty'])
 write(P/'eval.json',{f.stem:sha(f) for f in P.glob('*.tok') if f.stem not in ['C','T']})
 write('prompt_example.json',ms[-1])
 design=read('design.json')
 assert all(sha(f)==h for f,h in design['digests'].items())
 write('plan.json',dict(files={f:sha(f) for f in ['design.json','bench.py','inputs.py','prep.py','cases.jsonl','train.json','real.md','facts.md','blind.py','metrics.py']}))
 print('Eval',len(allrows),'speed shards',list(map(len,shards)))
if __name__=='__main__':prepare()
