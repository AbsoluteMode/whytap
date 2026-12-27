from core import *
from pre import scan
def lost_repetition(x,z):
 a=Counter(w[:5] for w in words(x) if len(w)>=5)
 b=set(w[:5] for w in words(z))
 return sorted(k for k in set(a)-b if a[k]>=2)
def score(r):
 x=r['raw'];z=outcome(r)
 if x==z:return []
 w=words(x);t=words(z)
 q=lost_repetition(x,z)
 return [v for v in q if v not in ('короч','слуша','смотр','допус','получ','тогда','этого','самом','такое','котор','точне','тепер','когда','вообщ','навер','имеет','чтобы','значи','както','такие','именн','потом','сказа','говор','сейча','хотел','вотэт','вроде','давай','котор','такой','прямо','таком','всяко','вообщ','просто','ладно','скажу')]
if __name__=='__main__':
 for p in sorted(Path('src').glob('*.psv')):
  hints=[]
  for j,g,fl,e in scan(p,(Path('review')/(p.stem+'.done')).is_file()):
   for r in g:
    m=score(r)
    if m:hints.append([r['id'],m])
  if hints:print(p.stem,len(hints),hints[:13])
