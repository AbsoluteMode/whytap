"""Offline-only contamination screen. Keeps old text outside of the deliverable."""
from corpus import *
def shingles(s,n=8):
 w=words(s)
 return {' '.join(w[j:j+n]) for j in range(len(w)-n+1)}
def phrases(xs):
 exact=set(); chunks=set()
 for s in xs:
  if not isinstance(s,str) or not s.strip() or s==PASS:continue
  exact.add(norm(s));chunks.update(shingles(s))
 return exact,chunks
def texts(rs):
 for r in rs:
  for k in ['raw','target','dirty','clean','plain','a','b']:
   if k not in r:continue
   v=r[k]
   if isinstance(v,dict):yield from texts([v])
   elif isinstance(v,str):yield v
def load_previous():
 root=Path(os.environ['R7']);v4=Path(os.environ['V4']);old=Path(os.environ['PRIV'])
 v3=next((root.parent.parent.parent/'23').glob('*/Whytap-Qwen3.5-4B-v3/smart')) if 'V3' not in os.environ else Path(os.environ['V3'])/'smart'
 groups={}
 for name,ps in [('smart_v3',[v3/f'{s}.jsonl' for s in ['train','test']]),('smart_v4',[v4/'data/smart'/f'{s}.jsonl' for s in ['train','test']]),('smart_ru100',[root.parent/'smart-realistic-ru/smart'/f'{s}.jsonl' for s in ['train','test']]),('smart_ab5',[root.parent/'Whytap-Smart-AB5/audit/cases.jsonl']),('smart_pass6',[root/'audit/cases.jsonl']),('smart_ru7',[root/'audit'/f'{s}.jsonl' for s in ('train-T','train-C','reserve','heldout')]+[root/'next/next.jsonl'])]:
  groups[name]=[r for p in ps for r in rows(p)]
 groups['previous_eval']=[r for r in json.loads(gzip.decompress((old/'eval.key.gz').read_bytes())) if r['task']=='smart']
 assert len(groups['previous_eval'])>=59
 groups['private']=[dict(raw=r['raw'],target=r['ref']) for r in rows(old/'ru7/diagnosis.private')]
 assert len(groups['private'])==59
 counts={k:len(v) for k,v in groups.items()}
 return phrases(texts(r for rs in groups.values() for r in rs)),counts
def check_sources():
 (exact,chunks),counts=load_previous()
 seen=defaultdict(set);flags={};g8=defaultdict(set)
 for p in sorted((HERE/'src').glob('*.psv')):
  for i,g,f in getsource(p,(HERE/'review'/(p.stem+'.done')).is_file()):
   if not g:continue
   t,h=phrases(texts(g))
   for s in t:seen[s].add(i)
   for s in h:g8[s].add(i)
   if t&exact or h&chunks:flags[i]=[len(t&exact),len(h&chunks)]
 print(counts,'collisions with older sets',flags)
 print('full duplicates',[sorted(v) for v in seen.values() if len(v)>1][:20])
 print('shared 8-grams',sorted(set(tuple(sorted(v)) for v in g8.values() if len(v)>1))[:30])
if __name__=='__main__':check_sources()
