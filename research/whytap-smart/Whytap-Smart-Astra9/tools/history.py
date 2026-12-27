"""Check old synthetic data in place. Don't package the older texts."""
from core import *
BASE=Path(__file__).resolve().parents[2]
EARLY=BASE
def refs():
 return {
 'smart_v3':[EARLY/'Whytap-Qwen3.5-4B-v3/smart'/(k+'.jsonl') for k in ('train','test','frozen_test','frozen_intent','frozen_control','continuation')],
 'qwen4_hold':[EARLY/'Whytap-Qwen4-LoRA/holdout-v1/test.jsonl'],
 'base':[BASE/'base4b/hold_smart.jsonl'],
 'smart_v4':[BASE/'Whytap-Qwen-4B-Corpus-v4/data/smart'/(k+'.jsonl') for k in ['train','test']],
 'ru100':[BASE/'smart-realistic-ru/smart'/(k+'.jsonl') for k in ['train','test','continuation']],
 'ab5':[BASE/'Whytap-Smart-AB5/audit/cases.jsonl'],
 'pass6':[BASE/'Whytap-Smart-RU7/audit/cases.jsonl'],
 'ru7':[BASE/'Whytap-Smart-RU7/audit'/(k+'.jsonl') for k in ['train-C','train-T','heldout','reserve']]+[BASE/'Whytap-Smart-RU7/next/next.jsonl'],
 'astra8':[BASE/'Whytap-Astra8/data/smart'/(k+'.jsonl') for k in ['train','test']]+[BASE/'Whytap-Astra8/diagnostics'/f'{k}.plain.jsonl' for k in ['train','test']]
 }
def texts(r):
 for k in ['raw','target','clean','dirty','plain','a','b']:
  if isinstance(r.get(k),str) and r[k]!=PASS:yield r[k]
 for m in r.get('messages',[]):
  if m['role']=='user':
   for x in re.findall('<transcript>(.*?)</transcript>',m['content'],re.S):yield x
def previous():
 ex=set();ng=set();meta={}
 for k,files in refs().items():
  count=0
  for f in files:
   for row in rows(f):
    count+=1
    for s in texts(row):
     if norm(s):ex.add(norm(s));ng.update(grams(s))
  meta[k]=dict(records=count,checked={'/'.join((Path('..') / p.relative_to(BASE)).parts[-3:]):sha(p) for p in files})
 return ex,ng,meta
def compare(groups):
 ex,ng,meta=previous()
 prev={};dups={};shared={}
 seen={};claims={}
 # Check every input and output, both variants within a family stay together.
 for i,g in sorted(groups.items()):
  xx=set();yy=set()
  for r in g:
   for s in [r['raw'],outcome(r)]:
    xx.add(norm(s));yy.update(grams(s))
  if xx&ex:prev[i]='earlier_text'
  elif yy&ng:prev[i]='earlier_8gram'
  if i in prev:continue
  if hit:=xx&seen.keys():dups[i]=seen[min(hit)];continue
  if hit:=yy&claims.keys():shared[i]=claims[min(hit)];continue
  seen.update({v:i for v in xx})
  claims.update({v:i for v in yy})
 return dict(earlier=prev,duplicates=dups,overlap=shared,prior=meta,distinct_prior_texts=len(ex),prior_8grams=len(ng))
if __name__=='__main__':
 from pre import scan
 gg={}
 for p in sorted(Path('src').glob('*.psv')):
  rv=Path('review')/(p.stem+'.done')
  for n,group,flags,bad in scan(p,rv.exists()):
   if not bad and group:gg[group[0]['family']]=group
 m=compare(gg)
 print(len(gg),m['distinct_prior_texts'],m['prior_8grams'])
 for k in ('earlier','duplicates','overlap'):print(k,len(m[k]),list(m[k].items())[:20])
 write('stage/preliminary.json',m)
