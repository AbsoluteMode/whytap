from pathlib import Path
import os,json,hashlib,subprocess,gzip,random
from tokenizers import Tokenizer
p=Path(os.environ['EXECROOT'])
o=p.parent/'ru7'
d=Path('../Whytap-Astra8')
def unpack(f):return json.load(gzip.open(f))
def writefile(g,a):
 b=gzip.compress(json.dumps(a,separators=(',',':')).encode(),mtime=0)
 (p/(g+'.tok')).write_bytes(b)
 return dict(n=len(a),sha=hashlib.sha256(b).hexdigest())
def rows(f):return [json.loads(q) for q in f.read_text().splitlines()]
def toks(items):
 proc=subprocess.run([str(p/'replay')],input=json.dumps(items).encode(),stdout=subprocess.PIPE,check=True)
 ms=[json.loads(l)['messages'] for l in proc.stdout.splitlines()]
 tokenizer=Tokenizer.from_file(os.environ['TOK'])
 def render(m):
  return ''.join('<|im_start|>'+z['role']+'\n'+z['content']+'<|im_end|>\n' for z in m)+'<|im_start|>assistant\n<think>\n\n</think>\n\n'
 return [[r.get('idx') or 'smart-'+r['id'],tokenizer.encode(render(m),add_special_tokens=False).ids] for r,m in zip(items,ms,strict=True)]
a=unpack(p/'astra.tok')
assert toks(rows(d/'data/smart/test.jsonl'))==a
diag=toks(rows(d/'diagnostics/test.plain.jsonl'))
old=json.load(open(o/'eval.json'))
def prior(n):
 f=o/(n+'.tok')
 assert hashlib.sha256(f.read_bytes()).hexdigest()==old[n]
 return unpack(f)
real=[x for j in range(4) for x in prior('speed'+str(j))]
historical=[r for r in unpack(p.parent/'eval.key.gz') if r['task']=='smart' and r['group'] in ('real','fresh')]
assert dict(toks(historical))==dict(real)
assert len(a)==320 and len(diag)==122 and len(real)==59
cases={'fresh1':a[:156],'fresh2':a[156:],'plain':diag,'short':prior('short'),'mixed':prior('mixed'),'real':real}
assert sum(len(v) for v in cases.values())==len(set(i for group in cases.values() for i,q in group))==785
spec={k:writefile(k,v) for k,v in cases.items()}
spec['warm']=writefile('warm',[prior('warm')])
Path('eval.json').write_text(json.dumps(spec,indent=2)+'\n')
print({k:v['n'] for k,v in spec.items()})
