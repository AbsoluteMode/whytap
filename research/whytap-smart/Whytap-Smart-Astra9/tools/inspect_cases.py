from core import *
from pre import scan
from screening import reviewflags
from extra import score

def data():
 m={}
 for p in sorted(Path('src').glob('*.psv')):
  for n,g,f,e in scan(p,(Path('review')/(p.stem+'.done')).exists()):
   for r in g:m[r['id']]=r
 if Path('curation.jsonl').exists():
  for c in rows('curation.jsonl'):
   i=c['id']
   if i in m:
    if c.get('drop'):
     for label in 'ab':m.pop(i[:-1]+label,None)
    else:m[i].update(c)
 return m
def pick(r):
 x=r['raw'];y=outcome(r);f=set(reviewflags(r))
 if x==y:return []
 fx=set()
 if (x.lower().count('пожалуйста')>0)!=(y.lower().count('пожалуйста')>0):fx.add('polite')
 if score(r):fx.add('repet')
 a=set(words(x));b=set(words(y))
 for k in ['примерно','кроме','похоже','вероятно','ровно','боюсь','думаю','пожалуй','кажется','раньше','вообще','позже','все','только','лишь','возможно','видимо','неизвестно','каждый','обязательно','обязательна','сразу','прямо','уж','обязательно','сейчас','почти','если','пока','предварительно','наверное','хотя','еще','отдельно','совсем','вряд','должен','именно','лучше','хуже','вроде','даже','минимум','максимум','нередко','очень']:
  if k in a-b:fx.add('lost')
  if k in b-a:fx.add('added')
 if any(re.search(w,y.lower()) and not re.search(w,x.lower()) for w in [r'\bпоэтому\b',r'\bиз-за\b',r'\bпотому что\b',r'\bтак что\b',r'\bтак как\b',r'\bпоскольку\b']):fx.add('cause')
 if ('?' in x) != ('?' in y):fx.add('question')
 if (set(words(y))-set(words(x)))&{w for v in r['vocab'] for w in words(v) if len(w)>2} and r['kind']!='term':fx.add('dict')
 wh=[w for w in words(y) if len(w)>4 and w[:5] not in {z[:5] for z in words(x)} and w[:5] not in {z[:5] for z in words(' '.join(r['vocab']))}]
 if len(set(wh))>=4:fx.add('paraphrase')
 return sorted(fx|f.intersection(['hedge','distractor','latin','quoted','number']))
if __name__=='__main__':
 m=data()
 if len(sys.argv)==1:
  rs={i:pick(r) for i,r in m.items()}
  print(Counter(k for f in rs.values() for k in f))
  for k in ['polite','cause','paraphrase','distractor','latin','quoted','number','added']:
   print(k,' '.join(i[3:] for i,f in rs.items() if k in f))
 else:
  done=set()
  for i,r in m.items():
   if all(a not in (i,i[3:],r['family']) for a in sys.argv[1:]) and not set(pick(r))&set(sys.argv[1:]):continue
   if r['family'] in done and '--one' in sys.argv:continue
   done.add(r['family'])
   print(i[3:],r['raw'],'➜',r['target'].replace('\n',' / '),(' | '+','.join(r['vocab']) if '--v' in sys.argv else ''))
