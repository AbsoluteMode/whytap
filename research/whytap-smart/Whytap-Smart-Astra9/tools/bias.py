"""Profile observable shortcut risks. Length groups and terminal punctuation are metadata only."""
from core import *
def bucket(r):
 n=len(words(r['raw']))
 return 'short' if n<=8 else 'mid' if n<20 else 'long'
def bysize(rs):
 def tally(g):
  def act(q):return q['target']==PASS
  def end(q):return bool(re.search(r'[.?!…][»”"]?$',q['raw']))
  return dict(n=len(g),unchanged=sum(map(act,g)),prefilled=sum(map(end,g)),needs_edits_and_prefilled=sum(end(q) and not act(q) for q in g),passWithVocab=sum(act(q) and bool(q['vocab']) for q in g),nWithVocab=sum(bool(q['vocab']) for q in g))
 return {k:tally([r for r in rs if k=='all' or bucket(r)==k]) for k in ['short','mid','long','all']}
def profile(groups):
 rs=[r for g in groups.values() for r in g]
 def put(dic,tag,arr):dic[tag]=bysize(arr)
 d={}
 put(d,'voice_only', [r for r in rs if r['series']=='voice'])
 put(d,'total',rs)
 for k in ['dev','test','train']:put(d,k,[r for r in rs if r['split']==k])
 def both(g):return all(re.search(r'[.?!…][»”"]?$',r['raw']) for r in g)
 flip=[g for g in groups.values() if len(g)==2 and len({r['target']==PASS for r in g})==2]
 d['pairs']=dict(pass_vs_change=len(flip),both_punctuated=sum(bool(both(g)) for g in flip),
   similar_length=sum(abs(len(words(g[0]['raw']))-len(words(g[1]['raw'])))<=3 for g in flip))
 return d
if __name__=='__main__':
 from assemble import sources,partition
 gs=defaultdict(list)
 for k,rs in partition(sources()[0]).items():
  for r in rs:gs[r['family']].append(r)
 info=profile(gs)
 write('stage/bias.json',info)
 for k in ('voice_only','total','train','dev','test'):
  print(k,*[(label,info[k][label]['unchanged'],info[k][label]['n']) for label in ('short','mid','long','all')])
 print('paired',info['pairs'])
