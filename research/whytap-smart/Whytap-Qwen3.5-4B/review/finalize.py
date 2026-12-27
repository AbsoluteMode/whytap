from quality import *
from copy import deepcopy
files=['helium.jsonl','extra_ru_en.jsonl','extra_de_fr.jsonl','extra_es_pt.jsonl','focus.jsonl']
ds={f:read(f) for f in files}
assert sha('helium.jsonl')=='e39c844cd9288e55337623cb424e9764d55e7d1c45a91b9ff59008aa96541824'
assert sha('../intent.jsonl')=='7292eadad43128b3ae4fa4cf6a44262a480ede7531bbea113f31d19af0a696d0'
initial=sum(ds.values(),[])
from copy import deepcopy
initial=deepcopy(initial)
seen=set()
audit=[]
for group in ('ru_en','de_fr','es_pt','focus'):
    for fix in read('fixes_'+group+'.jsonl'):
        f,n,u=fix['file'],fix['line'],fix['update']
        assert 1<=n<=len(ds[f]) and (f,n) not in seen and set(u)<={'raw','speech','previous','target','expected','kind'}
        seen.add((f,n))
        row=ds[f][n-1]
        assert set(u)<=set(row)
        before=deepcopy(row)
        row.update(u)
        if before!=row:audit.append(fix)
rows=sum(ds.values(),[])
assert len(rows)==3840
assert all(r['task'] in ('edit','smart') for r in rows)
p=read('gemini.jsonl')+initial[3000:]
print('distinct changes',len(audit),'final vs original',sum(u!=v for u,v in zip(rows,p)),'by language',Counter(u['lang'] for u,v in zip(rows,p) if u!=v))
write('train.jsonl',rows)
write('changes.jsonl',audit)
print('sha256',sha('train.jsonl'))
