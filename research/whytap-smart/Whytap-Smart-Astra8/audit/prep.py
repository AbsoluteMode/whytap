from pathlib import Path
import random,os,hashlib,json,gzip,collections
D=Path('../Whytap-Astra8/data/smart')
P=Path(os.environ['EXECROOT'])
def sha(b):return hashlib.sha256(b).hexdigest()
def read(s):return [json.loads(x) for x in (D/f'{s}.jsonl').read_text().splitlines()]
def tok(s):return (D/f'{s}.tokens.json.gz').read_bytes()
X=read('train'); Y=read('test')
d={r['id']:r for r in X}
assert len(d)==len(X)==3047 and len(Y)==320
assert not set(r['family'] for r in X)&set(r['family'] for r in Y)
for split,items in [('train',X),('test',Y)]:
 b=tok(split)
 assert sha(b)==json.load(open(D.parent.parent/'manifest.json'))['data/smart/'+split+'.tokens.json.gz']
 tokens=json.loads(gzip.decompress(b))
 assert len(tokens)==len(items) and all(i=='smart-'+r['id'] and y[-1]==248046 and 248046 not in y[:-1] and len(p)+len(y)<3500 for r,(i,p,y) in zip(items,tokens))
 if split=='test':(P/'astra.tok').write_bytes(gzip.compress(json.dumps([[i,p] for i,p,y in tokens]).encode(),mtime=0))
by=collections.defaultdict(list)
for r in X:by[r['family']].append(r['id'])
rng=random.Random(792161)
todo=sorted(by)
rng.shuffle(todo)
ids=[];stats={}; seen=set()
for n in (512,1536,3047):
 part=[]
 while len(ids)+len(part)<n:
  j=next(i for i,k in enumerate(todo) if len(by[k])<=n-len(ids)-len(part))
  fam=todo.pop(j)
  part.extend(by[fam]);seen.add(fam)
 rng.shuffle(part)
 ids+=part
 stats[n]=dict(families=len(seen),classes=collections.Counter(d[i]['kind'] for i in ids),domains=collections.Counter(d[i]['domain'] for i in ids),views=collections.Counter(d[i]['view'] for i in ids))
assert sorted(ids)==sorted(d)
order=[['smart-'+i for i in ids[j:j+8]] for j in range(0,len(ids),8)]
buf=json.dumps(order).encode()
(P/'order.gz').write_bytes(gzip.compress(buf,mtime=0))
(P/'smart.tok').write_bytes(tok('train'))
meta=dict(order=sha(buf),sha=sha(tok('train')),stats=stats)
Path('design.json').write_text(json.dumps(meta,indent=2)+'\n')
print(meta)
