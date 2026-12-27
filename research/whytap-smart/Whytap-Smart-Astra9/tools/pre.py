from core import *
def scan(p,review=False):
 rv=Path('review')/p.stem
 data=p.read_text().splitlines()
 issues=list(rows(rv.with_suffix('.jsonl'))) if review else []
 if review:assert list(map(int,rv.with_suffix('.done').read_text().split()))==[len(data),len(issues)],p
 repl={int(v['n']):v for v in issues}
 assert len(repl)==len(issues) and set(repl)<=set(range(1,len(data)+1))
 for n,line in enumerate(data,1):
  try:
   group=parse(p.stem,n,line,repl.get(n))
   yield n,group,sorted(set(x for r in group for x in flags(r))),None
  except Exception as e:yield n,[],[],str(e) or type(e).__name__
if __name__=='__main__':
 for p in sorted(Path('src').glob('*.psv')):
  rv=Path('review')/(p.stem+'.done')
  check=list(scan(p,rv.exists()))
  flat=[r for n,g,f,e in check for r in g]
  warn={n:f for n,g,f,e in check if f or e}
  print(p.stem,len(check),'rows',len(flat),'pass',sum(r['kind']=='pass' for r in flat),'risks',len(warn),'invalid',[(n,e) for n,g,f,e in check if e][:25])
  lines(Path('checks')/(p.stem+'.jsonl'),[dict(n=n,flags=f,error=e) for n,g,f,e in check if e or f])
