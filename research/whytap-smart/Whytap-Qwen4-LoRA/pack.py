import edit,smart,gzip,json
from pathlib import Path
out={}
for m in [edit,smart]:
    rows=m.cases()
    assert len({c['id'] for c in rows})==len(rows)
    assert len({c['messages'][-1]['content'] for c in rows})==len(rows)
    assert all(m.score(c,c['target']) for c in rows)
    out[m.__name__]=[{k:c[k] for k in ('id','split','messages','target')} for c in rows]
    print(m.__name__,len(rows))
Path('job/payload.gz').write_bytes(gzip.compress(json.dumps(out,ensure_ascii=False).encode(),mtime=0))
