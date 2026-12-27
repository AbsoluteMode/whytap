from pack_data import *
from copy import deepcopy
import quality
raw=read('supplement.jsonl')
assert sha('supplement.jsonl')=='79f3d63788e316e1d48e79d1d96f01a40e9ef2683ac30c33409f3b5cda71fbc9'
rows=deepcopy(raw)
seen=set()
for edit in read('north.patch.jsonl')+read('south.patch.jsonl'):
    n=edit['line']
    assert n not in seen and 1<=n<=len(raw)
    seen.add(n)
    assert set(edit['update']) <= {'target','raw','speech','previous','expected','kind'}
    rows[n-1].update(edit['update'])
assert rows[113]['raw']==rows[113]['target'] and rows[113]['lang']=='en'
# Include an audible restart, keeping both terms of address intact.
rows[113]['raw']=rows[113]['raw'].replace('how much steeper','how much, uh, how much steeper')
assert len(rows)==576
print('edits',sum(a!=b for a,b in zip(raw,rows)))
write('train_more.jsonl',rows)
tests=held()+read('probe_intent.jsonl')
if Path('fresh_private.jsonl').is_file():tests+=read('fresh_private.jsonl')
keys=set(map(key,tests))
train=read('train.jsonl')+rows
assert len(train)==len(set(map(key,train)))==4416
assert keys.isdisjoint(map(key,train))
overlap=set(g for k in keys for g in grams(k)) & set(g for r in train for g in grams(key(r)))
assert not overlap
quality.main('train_more.jsonl','more_final')
assert all(not r['fail'] for r in read('more_final.scores.jsonl'))
data={'smart':[],'edit':[]}
for n,r in enumerate(rows):
    data[r['task']].append(pack(r,'v2-more-'+str(n),'train'))
assert len(data['smart'])==384 and len(data['edit'])==192 and sum(r['target']==P for r in rows)==96
Path('extra.gz').write_bytes(gzip.compress(json.dumps(data,ensure_ascii=False).encode(),mtime=0))
print(sha('extra.gz'))
