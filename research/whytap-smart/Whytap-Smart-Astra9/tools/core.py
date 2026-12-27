"""Smart corpus packaging. No inference or private dataset is required to verify the export."""
from pathlib import Path
from collections import Counter,defaultdict
import json,re,hashlib,unicodedata,gzip,subprocess,os,random,sys
PASS='<WHYTAP_PASS>'
TOKSHA='87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4'
SLOT=re.compile(r'\[([^\[\]~]*)~([^\[\]~]*)\]')
def dump(x):return json.dumps(x,ensure_ascii=False,separators=(',',':'))
def read(p):return json.loads(Path(p).read_text())
def rows(p):
 with Path(p).open() as f:
  for line in f:
   if line.strip():yield json.loads(line)
def lines(p,rx):
 p=Path(p);p.parent.mkdir(exist_ok=True,parents=True)
 with p.open('w') as f:
  for x in rx:f.write(dump(x)+'\n')
def write(p,x):
 p=Path(p);p.parent.mkdir(exist_ok=True,parents=True)
 p.write_text(json.dumps(x,ensure_ascii=False,indent=2)+'\n')
def sha(p):
 h=hashlib.sha256()
 with Path(p).open('rb') as f:
  for b in iter(lambda:f.read(2**20),b''):h.update(b)
 return h.hexdigest()
def key(s):return hashlib.sha256(s.encode()).hexdigest()
def words(s):return re.findall(r'\w+',unicodedata.normalize('NFKC',s).casefold().replace('ё','е'))
def norm(s):return ' '.join(words(s))
def grams(s,n=8):
 w=words(s)
 return {' '.join(w[i:i+n]) for i in range(len(w)-n+1)}
def outcome(r):return r['raw'] if r['target']==PASS else r['target']
def render(messages):
 assert [m['role'] for m in messages]==['system','user']
 return ''.join('<|im_start|>'+z['role']+'\n'+z['content']+'<|im_end|>\n' for z in messages)+'<|im_start|>assistant\n<think>\n\n</think>\n\n'
def swift(exe,xs,score=False):
 out=[]
 for j in range(0,len(xs),128):
  args=[str(Path(exe).resolve())]+(['score'] if score else [])
  batch=xs[j:j+128]
  chunk=subprocess.run(args,input=dump(batch).encode(),capture_output=True,check=True)
  q=list(map(json.loads,chunk.stdout.splitlines()));assert len(q)==len(batch)
  out.extend(q)
 return out
def term(w,s):return bool(re.search(r'(?<!\w)'+re.escape(w)+r'(?!\w)',s,re.I))
def alternatives(k,x,t):
 assert bool(SLOT.search(x))==bool(SLOT.search(t)),'unpaired'
 assert not re.search(r'[\[\]~]',SLOT.sub('',x+t)),'brackets'
 return [(k,SLOT.sub(lambda m:m[h],x),SLOT.sub(lambda m:m[h],t)) for h in ([1,2] if SLOT.search(x) else [1])]
def parse(name,n,line,patch=None):
 patch=patch or {}
 assert set(patch)<=set('n why kind vocab raw target kind2 raw2 target2 line drop'.split()),'patch'
 if patch.get('drop'):return []
 source=patch.get('line',line)
 fields=source.split('|')
 edge=name.endswith('_edge')
 assert len(fields)==(7 if edge else 4),'fields'
 parts=[patch.get(k,v).strip() for k,v in zip(['kind','vocab','raw','target','kind2','raw2','target2'],fields)]
 k,v,x,t=parts[:4]
 vocab=[s.strip() for s in v.split(';') if s.strip()]
 assert len(vocab)<=8 and len({w.casefold() for w in vocab})==len(vocab),'vocab'
 if edge:items=[(k,x,t),tuple(parts[4:])]
 else:items=alternatives(k,x,t)
 ident=f'{name}-{n:03d}'
 out=[]
 for j,(kind,raw,target) in enumerate(items):
  x=raw.strip();y=target.replace('\\n','\n').strip()
  assert kind in ('term','scope','edit','thread','pass','trap'),'kind'
  assert (kind=='pass')==(y==PASS),'pass'
  assert x and y and x!=y,'copy'
  z=x if y==PASS else y
  assert not any(k in x+z for k in ('<WHYTAP_','<|','<transcript>','</transcript>','\t','\\n','|','[',']','~')),'special'
  assert not re.search(' {2,}| \n|\n |\n\n\n',x+';'+z),'space'
  assert not any(s.count('«')!=s.count('»') for s in (x,z)),'unclosed'
  assert '\n' not in x and words(x) and words(z),'empty'
  assert not z.endswith((',',':','-')),'truncated'
  assert kind!='term' or any(w in z and w not in x for w in vocab),'vocab_needed'
  assert not re.search(r'(?i)\b(?:sk-(?:proj-|ant-)?[A-Za-z0-9_-]{20}|[\w.+-]+@[a-z\d.-]+\.[a-z]{2,}|https?://|(?:\+?7|8)[- ()]*(?:\d[- ()]*){10}\b)',x+z),'contact'
  out.append(dict(id='a9-'+ident+'-'+('a' if j==0 else 'b'),family=ident,task='smart',lang='ru',domain=name.split('_')[0],series='edge' if edge else 'deep' if name.endswith('_deep') else 'voice',kind=kind,view='authored',raw=x,vocab=vocab,target=y,origin='gpt-6.3-astra',replay=False))
 if len(out)==2:
  assert len(set(r['raw'] for r in out))==len(set(outcome(r) for r in out))==2,'duplicate_pair'
  assert not any(r['target']==s['raw'] for r in out for s in out),'reverse_copy'
 return out
def flags(r):
 x=r['raw'];z=outcome(r); tags=set();a=words(x);b=words(z)
 if len(b)<.5*len(a):tags.add('short')
 if len(b)>1.55*len(a)+2:tags.add('expanded')
 if re.search(r'(?i)(?:^|\s)(\w{2,})\s+\1(?:$|\s|[.,?!])',z):tags.add('repeat')
 if re.search(r' [?!,.;]|\n[-–][^ ]',z):tags.add('space')
 if r['kind']=='pass' and re.search(r'(?i)\b(э-э|ой нет|короче говоря|как бы как)\b',z):tags.add('filler')
 if any(w in z and w not in x for w in r['vocab']) and r['kind']!='term':tags.add('vocab')
 if any(w in x and w not in z for w in re.findall(r'«[^»]+»',x)):tags.add('quote')
 if any(w in x and w not in z for w in re.findall(r'(?i)\b[\w.-]*\d[\w.-]*\b',x)):tags.add('number')
 if (set(a)-set(b))&set('только даже нельзя пока кроме если ли возможно наверно наверное скорее вроде кажется возможно ещё примерно минимум максимум должна нужно обязан пожалуйста'.split()):tags.add('modal')
 if a.count('не')!=b.count('не') or ('?' in x and '?' not in z):tags.add('logic')
 if re.search(r'\b(?:мне кажется|по-моему|может быть|я думаю|вряд ли)\b',x,re.I) and not re.search(r'\b(?:кажется|по-моему|может|думаю|вряд|наверное|пожалуй|возможно)\b',z,re.I):tags.add('hedge')
 return sorted(tags)
