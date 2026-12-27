from prep import *
def fixtures():
    fs={}
    for r in load("cases.jsonl"):
        for k in (['a','b'] if r['kind']=='long' else ['clean','dirty','plain']):
            idx=r['id']+'-'+k
            fs[idx]=dict(idx=idx,task='smart',lang='ru',raw=r[k],vocab=r['vocab'],condition=k,split=r['split'])
    return fs
def inputs():
    fs=fixtures()
    items=list(fs.values())
    ms=[x['messages'] for x in swift(items)]
    ps=encode(ms)
    groups=collections.defaultdict(list)
    for r,m,q in zip(items,ms,ps):
        assert len(m)==2 and m[1]['content'].endswith('<transcript>\n'+r['raw']+'\n</transcript>')
        groups[r['split']].append([r['idx'],'smart',r['condition'],q])
    # Previously tokenized historical inputs, same language hint and spelling order as in v4.
    hist={r['idx']:r for r in thaw(P.parent/'eval.key.gz') if r['task']=='smart' and r['group'] in ('real','fresh','vocab')}
    prior=[d for d in thaw(P.parent/'inference.private.gz') if d[0] in hist and d[2]=='on']
    assert len(prior)==len(hist)==83
    assert [z[-1] for z in prior]==encode([z['messages'] for z in swift([hist[z[0]] for z in prior])])
    groups['archive']=prior
    assert {g:len(v) for g,v in groups.items()}=={'dev':108,'test':180,'long':32,'archive':83}
    hashes={}
    for group,rows in groups.items():
        assert len(rows)==len(set(a[0] for a in rows))
        rows.sort(key=lambda a:len(a[-1]))
        f=P/(group+'.tok')
        freeze(f,rows)
        hashes[group]=sha(f)
        print(group,len(rows),len(rows[0][-1]),len(rows[-1][-1]))
    write(P/'eval.json',hashes)
    write('inputs.json',{k:v for k,v in hashes.items() if k!='archive'})
if __name__=='__main__':inputs()
