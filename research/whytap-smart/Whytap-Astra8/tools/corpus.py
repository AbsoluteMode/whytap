"""Deterministic compiler for authored Smart families. No model execution."""
from pathlib import Path
import sys,json,re,collections,hashlib,unicodedata,random,os,gzip,subprocess
from collections import Counter,defaultdict
HERE=Path(__file__).resolve().parent
PASS='<WHYTAP_PASS>'
SLOT=re.compile(r'\[([^\[\]~]*)~([^\[\]~]*)\]')
def dump(o):return json.dumps(o,ensure_ascii=False,separators=(',',':'))
def read(p):return json.loads(Path(p).read_text())
def rows(p):
 with Path(p).open() as f:
  for s in f:
   if s.strip():yield json.loads(s)
def write(p,x):
 p=Path(p);p.parent.mkdir(exist_ok=True,parents=True)
 p.write_text(json.dumps(x,ensure_ascii=False,indent=2)+'\n')
def lines(p,rs):
 p=Path(p);p.parent.mkdir(exist_ok=True,parents=True)
 with p.open('w') as f:
  for r in rs:f.write(dump(r)+'\n')
def sha(p):
 h=hashlib.sha256()
 with Path(p).open('rb') as f:
  for b in iter(lambda:f.read(1024*1024),b''):h.update(b)
 return h.hexdigest()
def key(x):return hashlib.sha256(x.encode()).hexdigest()
def words(s):return re.findall(r"\w+",unicodedata.normalize('NFKC',s).casefold().replace('ё','е'))
def norm(s):return ' '.join(words(s))
def outcome(r):return r['raw'] if r['target']==PASS else r['target']
def term(t,x):return bool(re.search(r'(?<!\w)'+re.escape(t)+r'(?!\w)',x,re.I))
def slot(x,n):return SLOT.sub(lambda m:m[n],x).replace('\\n','\n').strip()
def language(name):
 return 'en' if name.startswith('en_') else 'ru'
def getsource(path,review=False):
 name=path.stem
 rev=path.parent.parent/'review'/name
 text=path.read_text().splitlines()
 corrections={}
 if review:
  rv=list(rows(rev.with_suffix('.jsonl')))
  assert list(map(int,rev.with_suffix('.done').read_text().split()))==[len(text),len(rv)],name
  corrections={int(r['n']):r for r in rv}
  assert len(corrections)==len(rv) and all(1<=n<=len(text) for n in corrections),name
 for j,line in enumerate(text,1):
  ident=f'{name}-{j:03d}'
  patch=corrections.get(j,{})
  if patch.get('drop'):yield ident,[],['review'];continue
  a=line.split('|')
  if len(a)!=4:yield ident,[],['format'];continue
  kind,vc,raw,tgt=[patch.get(k,o).strip() for k,o in zip(('kind','vocab','raw','target'),a)]
  vocab=[v.strip() for v in vc.split(';') if v.strip()]
  risks=set()
  if kind not in ('term','fix','keep','long','pass'):risks.add('kind')
  if len(vocab)>8 or len(set(v.casefold() for v in vocab))!=len(vocab):risks.add('vocab')
  if (tgt==PASS)!=(kind=='pass'):risks.add('pass_kind')
  if bool(SLOT.search(raw))!=bool(SLOT.search(tgt)):risks.add('unpaired')
  for s in (raw,tgt):
   if any(k in SLOT.sub('',s) for k in ('[',']','~')):risks.add('bracket')
  alt=bool(SLOT.search(raw));group=[]
  for m in ([1,2] if alt else [1]):
   x,y=slot(raw,m),slot(tgt,m)
   z=x if y==PASS else y
   if not x or not z or x==y:risks.add('same')
   if '<WHYTAP_' in x+z or '<|' in x+z or '<transcript>' in x+z:risks.add('control')
   if re.search(r' {2,}|\t|\\n| \n|\n | [?!,.;]|\n\n\n',x+';'+z):risks.add('spacing')
   if any(s.count('«')!=s.count('»') for s in (x,z)):risks.add('quotes')
   if kind=='term' and not any(w in z and w not in x for w in vocab):risks.add('missing_term')
   if len(words(z))==0:risks.add('empty')
   if len(words(z))<len(words(x))*.40:risks.add('short')
   if len(words(z))>len(words(x))*1.55+2:risks.add('expanded')
   if z.endswith((',',':','-')):risks.add('tail')
   if kind=='long' and '\n' not in z:risks.add('single')
   if re.search(r'(?:^|\s)(\w{2,})\s+\1(?:\s|[.?!,]|$)',z,re.I):risks.add('repeat')
   if re.search(r'\b(?:ой нет|то есть то есть|э-э|эм-м)\b',z,re.I):risks.add('filler')
   if any(w in ('тоже','пожалуйста','пока','вроде','наверное','возможно','бы','только','не','если','нельзя','даже','кажется') and w not in words(z) for w in words(x)):risks.add('modality')
   if re.findall(r'\d+(?:[.,:]\d+)?',x)!=re.findall(r'\d+(?:[.,:]\d+)?',re.sub(r'(?m)^\d+[.)] ','',z)):risks.add('digits')
   if kind not in ('pass','term') and any(term(w,z) and not term(w,x) for w in vocab):risks.add('term_added')
   if not re.search(r'(?i)[а-яё]',z) and language(name)=='ru':risks.add('language')
   if len(words(x))>125:risks.add('length')
   group.append(dict(id='a8-'+ident+('-a' if m==1 else '-b'),family=ident,task='smart',lang=language(name),domain=name,kind=kind,view='authored',raw=x,vocab=vocab,target=y))
  if alt:
   if group[0]['raw']==group[1]['raw'] or group[0]['target']==group[1]['target']:risks.add('pair')
   elif norm(group[0]['raw'])==norm(group[1]['raw']):risks.add('punct_pair')
  yield ident,group,sorted(risks)
BLOCK={'kind','format','pair','same','control','unpaired','empty','pass_kind','vocab','bracket','review','tail','quotes','spacing','missing_term'}
def checker(review=False):
 errors=Counter()
 bad=0;ns=0;examples=0
 for p in sorted((HERE/'src').glob('*.psv')):
  if review and not (HERE/'review'/(p.stem+'.done')).exists():continue
  for i,g,flags in getsource(p,review):
   ns+=1;examples+=len(g);errors.update(flags)
   if set(flags)&BLOCK:
    bad+=1;print(i,','.join(flags))
 print('families',ns,'records',examples,'hard',bad,errors)
if __name__=='__main__':checker('--review' in sys.argv)
