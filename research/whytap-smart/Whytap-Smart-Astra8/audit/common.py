from pathlib import Path
import os,json,re,gzip,hashlib,subprocess,random,collections,sys
D=Path("../Whytap-Astra8")
P=Path(os.environ['EXECROOT'])
O=P
def pack(x):return json.dumps(x,ensure_ascii=False,separators=(',',':'))
def lines(path,x):Path(path).write_text(''.join(pack(r)+'\n' for r in x))
def load(path):return [json.loads(x) for x in Path(path).read_text().splitlines() if x.strip()]
def read(path):return json.loads(Path(path).read_text())
def write(path,a):Path(path).write_text(json.dumps(a,ensure_ascii=False,indent=2)+'\n')
def sha(p):return hashlib.sha256(Path(p).read_bytes()).hexdigest()
def freeze(path,obj):Path(path).write_bytes(gzip.compress(json.dumps(obj,separators=(',',':')).encode(),mtime=0))
def thaw(path):return json.loads(gzip.decompress(Path(path).read_bytes()))
def swift(batch):
    proc=subprocess.run([str(O/'replay')],input=pack(batch).encode(),stdout=subprocess.PIPE,check=True)
    a=[json.loads(i) for i in proc.stdout.splitlines()]
    assert len(a)==len(batch)
    return a
def clean(s):return re.sub(r'[^\w]+','',s.casefold())
def simple(s):return clean(s).replace('ё','е')
def words(s):return re.findall(r'\w+',s.casefold())
