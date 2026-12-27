"""Evaluation only. Do not mount the private folder or send the answer key."""
import sys,json,re,os,gzip,hashlib
from pathlib import Path
V=Path(os.environ['V4']);P=Path(os.environ['PRIV'])
A=Path(os.environ['PILOT']);B=Path(os.environ['BASE'])
def load(p):return list(map(json.loads,p.read_text().splitlines()))
def freeze(p,a):p.write_bytes(gzip.compress(json.dumps(a,ensure_ascii=False,separators=(',',':')).encode(),mtime=0))
def thaw(p):return json.loads(gzip.decompress(p.read_bytes()))
def prepare():
    sys.path.insert(0,str(B))
    from ordered import fields
    key=[];queries=[]
    for z in load(B/'fixture/synthetic.jsonl'):
        r,m=z['row'],z['messages']
        if r['task']=='edit':
            assert r['live']
            m=fields(m,'previous')
        elif r['group'] not in ('structure','vocab'):continue
        key.append(r)
        queries.append((r['idx'],r['task'],'on',m))
    for z in load(A/'smart/test.jsonl'):
        key.append(dict(z,idx=z['id'],group='pilot'))
    for z in load(A/'eval/requests.jsonl'):
        queries.append((z['id'],'smart',z['condition'],z['messages']))
    pub=(len(key),len(queries))
    prior=Path(os.environ['PREV'])
    rows,idx=thaw(prior/'smart1.key.gz')
    ids={r['idx'] for r in rows if r['group'] in ('fresh','real')}
    assert len(ids)==59
    messages={q['id']:q['messages'] for q in thaw(prior/'smart1.in.gz')}
    key.extend(r for r in rows if r['idx'] in ids)
    queries.extend((i,'smart','on',messages[k]) for i,v,k in idx if v=='base' and i in ids)
    assert len(key)==len({r['idx'] for r in key})
    assert len(queries)==len({(i,c) for i,t,c,m in queries})
    assert set(r['idx'] for r in key)=={x[0] for x in queries}
    assert all(len(q[-1])==2 and all(set(m)=={'role','content'} for m in q[-1]) for q in queries)
    freeze(P/'eval.key.gz',key);freeze(P/'eval.in.gz',queries)
    print('public cases and queries',pub,'additional paired',len(ids),'total',len(queries))
if __name__=='__main__':prepare()
