from inspect_cases import *
def differential(g):
 def diff(a,b):
  return [w for w in words(a) if w not in set(words(b))]
 x,y=g
 ax,bx=map(lambda z:z['raw'],g)
 ay,by=map(outcome,g)
 u,v=diff(ax,bx),diff(bx,ax)
 s,t=diff(ay,by),diff(by,ay)
 specials=set('не нет только кроме все каждый одну все два весь всех оба одного одну вторую сразу еще лишь пока если можно нельзя должен будет ли хотя совсем после до или кроме обязательно никому никого никогда без позже раньше'.split())
 flags=[]
 for i,j,k in [(u,s,t),(v,t,s)]:
  if set(i)&set(k)&specials:flags.append('flipped')
  if set(i)&specials-set(j):flags.append('lost')
  if i and not j:flags.append('empty')
  if len(set(i))>=3 and not set(i)&set(j):flags.append('div')
 if not (u or v):flags.append('same_input')
 if not (s or t):flags.append('same_target')
 return flags,[u,v,s,t]
if __name__=='__main__':
 m=data()
 count=Counter()
 take=set(sys.argv[1:])
 for i,r in m.items():
  if i.endswith('-b') or i[:-1]+'b' not in m:continue
  g=[r,m[i[:-1]+'b']]
  fl,d=differential(g)
  count.update(set(fl))
  if 'all' in take or take&set(fl):print(i[3:-2],','.join(fl),' | '.join(' '.join(v) for v in d))
 print(count)
