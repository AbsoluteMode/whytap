from quality import *
import edit,smart,gzip,random
def pack(r,idx,split):
    code=r['lang']
    if r['task']=='smart':
        system=smart.FULL
        user=f"Input language hint: {code}\n\nTranscription mode: smart\n\n<transcript>\n{r['raw']}\n</transcript>"
        answer=r.get('target')
    else:
        mode=r['mode']
        system=edit.SYSTEM['correction' if r['kind']=='correct' else mode]
        keys=['previous','speech']
        if random.Random(idx).getrandbits(1):keys.reverse()
        query=edit.encode({k:r[k] for k in keys}).replace('/', '\\/')
        user=f"Input language hint: {code}\n\nTranscription mode: {mode}\n\n{query}"
        answer=edit.encode(r['target']) if 'target' in r else None
    row=dict(id=idx,split=split,messages=[dict(role='system',content=system),dict(role='user',content=user)])
    if split=='train':
        assert answer and not idx.startswith('local-')
        row['target']=answer
    return row
def datasets(private=True,train=True):
    data={'smart':[],'edit':[]}
    index={}
    def add(r,idx,group):
        assert idx not in index
        index[idx]=dict(r,group=group)
        data[r['task']].append(pack(r,idx,'train' if group=='train' else 'test'))
    for i,r in enumerate(read('train.jsonl') if train else []):
        assert r['task'] in data and set(r).isdisjoint({'group','result','private','id'})
        add(r,f"v2-{i:04}",'train')
    for r in read('control.jsonl'):
        task=r['id'].split('-')[0]
        v=src(r)
        a=dict(task=task,kind=r['kind'],lang='ru',group='original',target=r['target'])
        if task=='edit':a.update(mode=r['mode'],previous=v[0],speech=v[1],target=json.loads(r['target']))
        else:a.update(raw=v[0])
        index[r['id']]=a
        data[task].append({k:r[k] for k in ('id','split','messages')})
    for f,group,n in [('test.jsonl','multilingual',120),('intent.jsonl','intent',72)]:
        rows=read(f)
        assert len(rows)==n
        for i,r in enumerate(rows):add(r,f"{group}-{i:03}",group)
    if private:
        gold={s['id']:s for s in read('real_expanded.jsonl')}
        for r in read('real_private.jsonl'):
            if r['group']!='validation':continue
            g=gold[r['id']]
            assert not g.get('exclude')
            add(dict(task='smart',lang='ru',kind='real',raw=r['raw'],target=g['target'],uncertain=g.get('uncertain',False)), 'local-'+r['id'],'validation')
        for r in read('regression_private.jsonl'):
            add(r,'local-focus-'+r['task'],'diagnostic')
    return data,index
if __name__=='__main__':
    data,index=datasets(Path('real_private.jsonl').is_file())
    grades=read('final.scores.jsonl')
    assert len(grades)==3840 and not [g for g in grades if g['fail']]
    assert Counter((r['lang'],r['task']) for r in read('train.jsonl'))==Counter({(l,t):320 for t in data for l in ('en','ru','es','de','fr','pt')})
    train=[key(r) for r in index.values() if r['group']=='train']
    tests=[key(r) for r in index.values() if r['group']!='train']
    assert len(train)==len(set(train)) and set(train).isdisjoint(tests+list(map(key,held())))
    for t,rows in data.items():
        assert sum(r['split']=='train' for r in rows)==1920
        assert all((r['split']=='test')==('target' not in r) for r in rows)
        print(t,Counter(index[r['id']]['group'] for r in rows))
    assert sha('train.jsonl')==Path('approved.sha256').read_text().strip()
    data={task:[r for r in rows if r['split']=='train'] for task,rows in data.items()}
    assert len(data['edit'])==len(data['smart'])==1920
    Path('payload.gz').write_bytes(gzip.compress(json.dumps(data,ensure_ascii=False).encode(),mtime=0))
    print('bytes',Path('payload.gz').stat().st_size,sha('payload.gz'))
