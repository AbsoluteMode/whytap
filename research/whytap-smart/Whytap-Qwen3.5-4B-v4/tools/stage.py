from pathlib import Path
import os,json,gzip,hashlib
D=Path(os.environ['DATA'])
P=Path(os.environ['EXECROOT'])
def load(path):return [json.loads(x) for x in path.read_text().splitlines()]
def freeze(p,obj):p.write_bytes(gzip.compress(json.dumps(obj,ensure_ascii=False,separators=(',',':')).encode(),mtime=0))
def thaw(p):return json.loads(gzip.decompress(p.read_bytes()))
if __name__=='__main__':
    manifest=json.loads((D/'manifest.json').read_text())
    lengths={r['id']:r for r in load(D/'audit/lengths.jsonl')}
    decisions={r['id']:r for r in load(D/'audit/decisions.jsonl')}
    out=[];held=[];train=set()
    for task,nt,nh in [('smart',2013,221),('edit',2665,246)]:
        for split,n in [('train',nt),('test',nh)]:
            f=D/'data'/task/(split+'.messages.jsonl')
            assert hashlib.sha256(f.read_bytes()).hexdigest()==manifest[str(f.relative_to(D))]
            rows=load(f)
            assert len(rows)==n and len({r['id'] for r in rows})==n
            for r in rows:
                assert r['split']==split and not decisions[r['id']]['reason'] and lengths[r['id']]['task']==task
                assert len(r['messages'])==2 and [m['role'] for m in r['messages']]==['system','user']
                assert set(r)=={'id','messages','split','target'}
                r['id']=task+'-'+r['id']
            if split=='train':
                train.update(r['id'] for r in rows)
                freeze(P/(task+'.gz'),rows)
                print(task,len(rows),sum(len(s['target']) for s in rows))
            else:
                held.extend([r['id'],task,'on',r['messages']] for r in rows)
                out.extend(dict(r,group='corpus',idx=task+'-'+r['id']) for r in load(D/'data'/task/'test.jsonl'))
    assert len(train)==4678 and len(held)==467 and not train.intersection(h[0] for h in held)
    freeze(P/'hold.in.gz',held);freeze(P/'hold.key.gz',out)
