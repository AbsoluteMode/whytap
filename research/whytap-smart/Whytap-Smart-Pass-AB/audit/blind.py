from metrics import *
def hidden(group,rows):
    for judge in [0,1]:
        rng=random.Random(829111+judge)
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
