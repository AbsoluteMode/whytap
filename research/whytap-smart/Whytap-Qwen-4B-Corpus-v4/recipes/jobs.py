import os,json,hashlib
from pathlib import Path
from prompts import plan,prompt
P=Path(os.environ['PRIV'])
W=(Path(__file__).parent/'worlds.txt').read_text().splitlines()
assert len(set(W))==len(W)==240
vendors=['sonnet','sol']
def vendor(t,i):return vendors[(i//2+i+int(t=='smart'))%2]
def put(v,name,s,cap):
    d=P/'bulk'/v
    p=d/(name+'.job')
    r=json.dumps(dict(id=name,prompt=s,cap=cap),ensure_ascii=False)
    if p.exists():
        assert p.read_text()==r
        return
    tmp=p.with_suffix('.tmp')
    tmp.write_text(r)
    tmp.replace(p)
def files():
    for i in range(len(W)):
        for t in ['smart','edit']:
            yield i,t,vendor(t,i),'g%03d%s'%(i,t[0])
if __name__=='__main__':
    import sys
    for i,t,v,n in files():
        if i<int(sys.argv[1]):put(v,n,prompt(t,i,W[i]),5500 if i>=12 and v=="sonnet" else 4400)
