from assess_ab import *
def hidden(group,rows):
    for judge in [0,1]:
        rng=random.Random(938109+judge)
        ids=list(rows)
        rng.shuffle(ids)
        blind=[];index={}
        for j,i in enumerate(ids,1):
            case='q'+str(j)
            r=rows[i]
            options=collections.defaultdict(list)
            for v,txt in r['outputs'].items():options[txt].append(v)
            vals=list(options.items());rng.shuffle(vals)
            blind.append(dict(case=case,**r['data'],options={chr(65+p):s for p,(s,_) in enumerate(vals)}))
            index[case]=[i,[names for _,names in vals]]
        path=P/(group+str(judge))
        assert not path.with_suffix('.tsv').exists()
        lines(path.with_suffix('.private'),blind)
        freeze(path.with_suffix('.gz'),index)
        print(group,judge,len(blind),sum(len(row['options']) for row in blind))
def finalize():
    spec=lock()
    selected=read('choice.json')
    step=selected['chosen']
    assert choose(selected['dev'])==step
    assert selected['plan']==sha('plan.json')
    casefile=process('test',step)
    lines('test.jsonl',casefile)
    write('test_metrics.json',dict(step=step,stats=summary(casefile),comparison=delta(casefile)))
    print('short',delta(casefile))
    nonexact={}
    for row in casefile:
        r=row['case']
        for k in ('plain','dirty'):
            if all(row[v][k]['valid'] and row[v][k]['text']==r['clean'] for v in ARMS):continue
            nonexact[r['id']+'-'+k]=dict(data=dict(input=r[k],ideal=r['clean'],vocab=r['vocab']),outputs={v:row[v][k]['text'] for v in ARMS})
    hidden('quality',nonexact)
    longfile=process('long',step)
    lines('long.jsonl',longfile)
    panel={}
    for row in longfile:
        r=row['case']
        for k in ('a','b'):
            data=dict(input=r[k],vocab=r['vocab'],facts=r['facts'],difference=r['delta'],variant={'a':'А','b':'Б'}[k])
            panel[r['id']+'-'+k]=dict(data=data,outputs={v:row[v][k]['text'] for v in ARMS})
    hidden('facts',panel)
    data,outs=process('archive',step)
    old={i:z['v4'] for i,c,z in thaw(O/'smart.scored.gz') if c=='on'}
    outs['prior']=old
    panel={};vocab=[]
    for i,r in data.items():
        z={v:outs[v][i] for v in outs}
        if r['group']=='vocab':
            vocab.append(dict(case=r,**z));continue
        panel[i]=dict(data=dict(input=r['raw'],vocab=r['vocab']),outputs={v:x['text'] for v,x in z.items()})
    assert len(panel)==59 and len(vocab)==24
    lines('vocab.jsonl',vocab)
    hidden('real',panel)
    freeze(P/'real.gz',[[i,data[i],{v:outs[v][i] for v in outs}] for i in panel])
if __name__=='__main__':finalize()
