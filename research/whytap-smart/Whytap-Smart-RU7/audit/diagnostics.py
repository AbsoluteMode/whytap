from reports import *
from prepare import PASS,historical
from statistics import mean
def contains(x,w):
 return bool(re.search(r'(?<!\w)'+re.escape(w)+r'(?!\w)',x,re.I))
def required(r):
 return [w for w in r['vocab'] if contains(r['target'],w) and not contains(r['raw'],w)]
def profile(a):
 return dict(n=len(a),lastPunct=sum(r['raw'].endswith(('.', '!', '?', '…')) for r in a),lastQuestion=sum(r['raw'].endswith('?') for r in a),anyVocabInTarget=sum(any(contains(r['target'],w) for w in r['vocab']) for r in a),
   newVocab=sum(bool(required(r)) for r in a),meanWords=round(mean(len(words(r['raw'])) for r in a),2),
   passCount=sum(r['target']==PASS for r in a))
def inspect():
 a,b=[dict(x.split() for x in (P/f'tax{j}.tsv').read_text().splitlines()) for j in (0,1)]
 cnt=Counter(a[x] for x in a if b[x]==a[x])
 assert sum(cnt.values())==51
 diag=dict(agreement=cnt)
 c,t=map(load,['train-C.jsonl','train-T.jsonl'])
 diag['profiles']={k:profile(l) for k,l in [('C',[x for x,y in zip(c,t) if x!=y]),('T',[y for x,y in zip(c,t) if x!=y]),('real',historical()),('held',load('heldout.jsonl'))]}
 for group in ['held','real']:
  data=thaw(P/(group+'.gz'))
  report={}
  for v in ARMS:
   terms=[(r,y[v],required(r)) for i,r,y in data if required(r)]
   def wrong(r,z):
    return any(contains(z,w) and not contains(r['raw'],w) and not contains(r['target'],w) for w in r['vocab'])
   report[v]=dict(termCases=len(terms),ignoringCase=sum(all(contains(z['text'],w) for w in ws) for r,z,ws in terms),rightSpelling=sum(all(w in z['text'] for w in ws) for r,z,ws in terms),unexpected=sum(wrong(r,y[v]['text']) for i,r,y in data),
     invalid=sum(not y[v]['valid'] for i,r,y in data),changed=sum(y[v]['changed'] for i,r,y in data),tokens=mean(y[v]['tokens'] for i,r,y in data),
     passOnNeeds=sum(r['target']!=PASS and y[v]['action']=='pass' for i,r,y in data))
  diag[group]=report
 diag['totals']={}
 for v in ARMS:
  answers=[y[v] for group in ('real','held') for i,r,y in thaw(P/(group+'.gz'))]+[z for group in ['test','long'] for row in load(group+'.jsonl') for z in row[v].values()]
  assert len(answers)==343
  diag['totals'][v]=dict(n=len(answers),truncated=sum(o['truncated'] for o in answers),invalid=sum(not o['valid'] for o in answers),markerLeaked=sum(PASS in o['text'] for o in answers))
 write('diagnostics.json',diag)
 print(pack(diag))
if __name__=='__main__':inspect()
