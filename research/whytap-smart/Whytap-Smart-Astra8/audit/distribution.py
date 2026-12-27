from readout import *
import statistics
def stats(rows):
 lengths=[len(words(r['raw'])) for r in rows]
 n=len(rows)
 def needterm(r):
  def contains(x,w):return bool(re.search(r'(?<!\w)'+re.escape(w)+r'(?!\w)',x,re.I))
  return any(contains(r['target'],w) and not contains(r['raw'],w) for w in r['vocab'])
 return dict(n=n,median=statistics.median(lengths),max=max(lengths),atLeast20=sum(k>=20 for k in lengths),
    clean=sum(r['target']==PASS for r in rows),
    term=sum(needterm(r) for r in rows),
    withVocab=sum(bool(r['vocab']) for r in rows),
    multiline=sum('\n' in r['target'] for r in rows),
    punctuated=sum(bool(re.search(r'[.?!…][»”"]?$',r['raw'])) for r in rows))
x=load(D/'data/smart/train.jsonl')
z=cases()
groups={'train':x,'train_original':[r for r in x if r['view']=='authored'],'test':[r for r in z.values() if r['view']=='authored'],'private':[r for r in z.values() if r['view']=='real']}
info={k:stats(v) for k,v in groups.items()}
for key,st in info.items():print(key,st)
write('distribution.json',info)
