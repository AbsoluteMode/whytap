from prep import *
from collections import Counter
import statistics
SIX=Path(os.environ['SIX'])
PRE=Path(os.environ['PRE'])
FIVE=Path(os.environ['FIVE'])
PASS='<WHYTAP_PASS>'
def historical():
 return [dict(r,split='real') for r in thaw(P.parent/'eval.key.gz') if r['task']=='smart' and r['group'] in ('real','fresh')]
def corpus():
 rng=random.Random(7618)
 first=['speech','discussion','devtalk','longchat']
 files=first+['hold-space','hold-lab']
 prior=Path(os.environ['PRIOR'])/'smart'
 real=historical()
 assert len(real)==59
 def spans(s):
  w=words(s.replace('ё','е'))
  return {tuple(w[j:j+8]) for j in range(len(w)-7)}
 def texts(rs):
  return [r[k] for r in rs for k in ('raw','target','clean','dirty','plain','a','b') if k in r and r[k]!=PASS]
 def exclusions(rs):
  ts=texts(rs)
  return set(map(simple,ts)),set().union(*map(spans,ts))
 realtexts,priv=exclusions(real)
 d=load(D/'data/smart/train.jsonl')
 priorCases=load(PRE/'cases.jsonl')
 check=priorCases+load(D/'data/smart/test.jsonl')+load(prior/'test.jsonl')
 oldtext,oldgrams=exclusions(check+d+load(prior/'train.jsonl')+load(Path(os.environ['AB'])/'cases.jsonl'))
 seen=set(); gseen=set();train=[];held=[];reserve=[];audit=[]
 for name in files:
  a=load(name+'.jsonl')
  rv=load('review-'+name+'.jsonl')
  corrections={r['line']:r for r in rv}
  assert len(corrections)==len(rv) and set(corrections)<=set(range(1,len(a)+1))
  pool=[]
  for j,r in enumerate(a,1):
   idx=f'{name}-{j:02d}'
   if j in corrections:
    c=corrections[j];audit.append(dict(id=idx,old=r['target'],**c))
    if c['target']==None:continue
    r['target']=c['target']
   assert set(r)=={'raw','target','vocab'} and len(r['vocab'])==3 and r['target'].strip()==r['target'] and r['raw']!=r['target']
   t,g=exclusions([r])
   assert not (t&(realtexts|oldtext|seen) or g&priv),idx
   if name not in first: assert not g&gtrain,idx
   seen|=t
   gseen|=g
   pool.append(dict(id=idx,task='smart',lang='ru',**r))
  if name in first:
   rng.shuffle(pool)
   train+=pool[:40];reserve+=pool[40:];gtrain=set(gseen)
  else:held+=pool
 assert (len(train),len(held))==(160,72)
 lines('review.jsonl',audit);lines('reserve.jsonl',reserve);lines('heldout.jsonl',held)
 checktext,checkgrams=exclusions(check+held+real)
 assert not exclusions(train)[1]&checkgrams
 used={i[6:] for b in thaw(SIX/'order.gz')[:252] for i in b}
 remaining=[r for r in d if r['id'] not in used and not r['replay'] and not (set(map(simple,texts([r])))&checktext or exclusions([r])[1]&checkgrams)]
 rng.shuffle(remaining)
 def size(r,k):return len(words(r[k]))
 def dist(a,b):return abs(size(a,'raw')-size(b,'raw'))+abs(size(a,'target')-size(b,'target'))+abs(len(a['vocab'])-len(b['vocab']))/3
 def pick(candidates,key):
  r=min(candidates,key=key);remaining.remove(r)
  return {k:r[k] for k in ['id','task','lang','raw','target','vocab']}
 pairs=[]
 for t in sorted(train,key=lambda r:-size(r,'raw')):
  c=pick((r for r in remaining if r['lang']=='ru' and r['vocab'] and (r['target']==PASS)==(t['target']==PASS)),lambda r:dist(r,t))
  pairs.append((c,t))
 for lang,n in [('ru',60),('en',12),('pt',6),('de',6),('es',6),('fr',6)]:
  for i in range(n):
   z=pick((r for r in remaining if r['lang']==lang and (lang!='ru' or not r['vocab'])),lambda r:0)
   pairs.append((z,z))
 rng.shuffle(pairs)
 assert len(pairs)==256
 assert len(set(c['id'] for c,t in pairs)&set(t['id'] for c,t in pairs))==96
 for j,arm in enumerate('CT'):
  a=[pair[j] for pair in pairs]
  lines('train-'+arm+'.jsonl',a)
 print('review',len(audit),'reserve',len(reserve))
def tokenize():
 from tokenizers import Tokenizer
 tok=Tokenizer.from_file(os.environ['TOK']+'/tokenizer.json')
 stats={}
 original={i[6:]:(p,y) for i,p,y in thaw(FIVE/'A.tok')}
 for arm in 'CT':
  a=load('train-'+arm+'.jsonl')
  p=encode([r['messages'] for r in swift(a)])
  y=[tok.encode(r['target'],add_special_tokens=False).ids+[248046] for r in a]
  assert all(len(q)>1750 and len(b)<460 and tok.decode(b[:-1],skip_special_tokens=False)==r['target'] for r,q,b in zip(a,p,y))
  assert all(original[r['id']]==(q,b) for r,q,b in zip(a,p,y) if r['id'] in original)
  data=[['smart-%03d'%j,q,b] for j,(q,b) in enumerate(zip(p,y))]
  path=P/(arm+'.tok');freeze(path,data)
  stats[arm]=dict(sha=sha(path),examples=len(a),languages=Counter(r['lang'] for r in a),passed=sum(r['target']==PASS for r in a),words=sum(len(words(r['raw'])) for r in a),vocab=Counter(len(r['vocab']) for r in a),promptTokens=sum(map(len,p)),answerTokens=sum(map(len,y)))
 assert stats['C']['passed']==stats['T']['passed']
 order=[[x[0] for x in data[j:j+4]] for j in range(0,len(data),4)]
 freeze(P/'order.gz',order)
 h=hashlib.sha256(json.dumps(order).encode()).hexdigest()
 write('train.json',dict(stats=stats,order=h,base=read(FIVE/'A.records')['252'],common=96,paired=160,seed=4287,steps=64))
 print(stats)
if __name__=='__main__':corpus();tokenize()
