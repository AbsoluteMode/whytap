from pathlib import Path
import os,json,re,gzip,hashlib,subprocess,random,collections,sys
D=Path(os.environ['DATA'])
P=Path(os.environ['EXECROOT'])
O=Path(os.environ['OLD'])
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
def prompt(m):
    assert [z['role'] for z in m]==['system','user']
    return ''.join('<|im_start|>'+z['role']+'\n'+z['content']+'<|im_end|>\n' for z in m)+'<|im_start|>assistant\n<think>\n\n</think>\n\n'
def encode(ms):
    from tokenizers import Tokenizer
    tok=Tokenizer.from_file(os.environ['TOK']+'/tokenizer.json')
    result=[]
    for j in range(0,len(ms),80):
        a=tok.encode_batch([prompt(m) for m in ms[j:j+80]],add_special_tokens=False)
        for t in a:
            ids=t.ids
            assert ids[-4:]==[248068,271,248069,271] and len(ids)<4040 and 248044 not in ids
            result.append(ids)
    return result
