"""Surface likely duplicates and review-sensitive differences. No labels are changed."""
from core import *
from pre import scan
import difflib,itertools
def near(groups):
 # Mask numbers then generate candidates from word bigrams. Confirm with ordered word similarity.
 buckets=defaultdict(set);pairs=Counter()
 cand=[]
 for g,group in groups.items():
  for r in group:
   for v in {r['raw'],outcome(r)}:
    w=tuple(re.sub(r'\d+','#',k) for k in words(v))
    if len(w)<4:continue
    k=len(cand);cand.append((g,w,r['id']))
    for b in set(zip(w,w[1:])):
     if len(buckets[b])<120:
      for j in buckets[b]:
       if g!=cand[j][0]:pairs[j,k]+=1
     buckets[b].add(k)
 high={}
 for (j,k),m in pairs.items():
  a,x,q=cand[j];b,y,t=cand[k]
  if m<max(1,int(.36*(min(len(x),len(y))-1))):continue
  if min(len(x),len(y))<.66*max(len(x),len(y)):continue
  score=round(difflib.SequenceMatcher(None,x,y,autojunk=False).ratio(),3)
  if score>=.775 and score>high.get((a,b),{}).get('match',0):
   high[a,b]=dict(first=q,second=t,match=score,x=' '.join(x),y=' '.join(y))
 return sorted(high.values(),key=lambda v:-v['match'])
def reviewflags(r):
 x=r['raw'];z=outcome(r);extra=set(flags(r))
 if r['target']==PASS:return sorted(extra)
 # Semantics often missed by mere checks of text length.
 for stem in ['возможно','вряд ли','не уверен','не обеща','не факт','пожалуйста','кажется','обязательн','предварительн','при условии','если честно','за исключен','по-моему','только после','потому что','пока не','по возможности','вместо того','никому','не раньше','не позже','не меньше','не больше','однако','выходит','главное','в крайнем случае']:
  if stem in x.lower() and stem not in z.lower():extra.add('qualification')
 if x.count('?')>z.count('?'):extra.add('question')
 if re.search(r'(?<![а-я])(?:не |ни |нельзя |никогда )',x,re.I) and not re.search(r'(?<![а-я])(?:не |ни |нельзя |никогда )',z,re.I):extra.add('negation')
 if r['kind']=='trap' and any(term(v,z) and not term(v,x) for v in r['vocab']):extra.add('distractor')
 if re.search('[a-zA-Z]',x) and set(re.findall(r'[a-zA-Z][\w.-]*',x))-set(re.findall(r'[a-zA-Z][\w.-]*',z)):extra.add('latin')
 if x.count('«')>z.count('«'):extra.add('quoted')
 if r['series']=='deep' and len(words(z))<.6*len(words(x)):extra.add('short_deep')
 return sorted(extra)
if __name__=='__main__':
 from assemble import sources
 gs,_=sources()
 nr=near(gs)
 print('Near duplicates',len(nr),nr[:4])
 lines('stage/near.jsonl',nr)
 fl=[]
 for i,g in gs.items():
  for r in g:
   tags=reviewflags(r)
   if tags:fl.append(dict(id=r['id'],flags=tags,raw=r['raw'],target=r['target'],vocab=r['vocab']))
 print('flags',len(fl),Counter(t for r in fl for t in r['flags']))
 lines('stage/flagged.jsonl',fl)
