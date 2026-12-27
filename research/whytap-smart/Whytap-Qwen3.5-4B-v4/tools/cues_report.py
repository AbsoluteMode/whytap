from export import *
def shape(raw):
    return len(raw.split())<20 and raw[0].isupper() and bool(re.search(r'[.!?…][»”"]?$',raw))
def stats(rows):
    a=[r for r in rows if shape(r['raw'])]
    return dict(total=len(rows),short_polished=len(a),keep=sum(r['target']==PASS for r in a),vocab=sum(bool(r['vocab']) for r in a),vocab_keep=sum(bool(r['vocab']) and r['target']==PASS for r in a))
def variant(raw,c):
    a=next(j for j,k in enumerate(raw) if k.isalpha())
    if c in ('lower','both'):raw=raw[:a]+raw[a].lower()+raw[a+1:]
    if c in ('omit','both'):raw=raw[:-1]
    return raw
def run():
    x=scored('smart')
    r=load(D/'data/smart/train.jsonl')
    populations=dict(train=r,train_new=[t for t in r if not t['replay']],test=[key[i] for i in groups()['corpus']],real=[key[i] for i in groups()['real']])
    out={g:{'all':stats(a),'ru':stats([r for r in a if r['lang']=='ru'])} for g,a in populations.items()}
    for tag in ('needs','real'):
        ids=[i for i in groups()[tag] if shape(key[i]['raw'])]
        out[tag+'_keep']=metric(ids,lambda i,v:x[i,'on'][v]['modelKeep'])
    d={}
    details={}
    for v in versions:
        a=read(P/('cycle'+v[1]+'-cues.json'))
        assert len(a)==96
        data={(z['id'],z['condition']):z for z in a}
        names=[i for i in groups()['vocab'] if key[i]['use_term']]
        assert len(names)==12
        d[v]={}
        for c in ('original','lower','omit','both'):
            z={}
            for i in groups()['vocab']:
                raw=variant(key[i]['raw'],c);s=data[i,c]['answer']
                assert not data[i,c]['truncated']
                t=raw if s.strip()==PASS else s
                z[i]=t
                row=details.setdefault((i,c),dict(id=i,condition=c,raw=raw,vocab=key[i]['vocab'],intended=key[i]['use_term']))
                row[v]=s
            controls=[i for i in groups()['vocab'] if not key[i]['use_term']]
            assert len(controls)==12
            assert not any(term.casefold() in key[i]['raw'].casefold() for i in controls for term in key[i]['vocab'])
            d[v][c]=dict(unwanted_terms=sum(any(t.casefold() in z[i].casefold() for t in key[i]['vocab']) for i in controls),controls=len(controls),exact_spelling=sum(key[i]['use_term'] in z[i] for i in names),total=len(names),
                unchanged_term_cases=sum(z[i]==variant(key[i]['raw'],c) for i in names),pass_term_cases=sum(data[i,c]['answer'].strip()==PASS for i in names),
                pass_all=sum(data[i,c]['answer'].strip()==PASS for i in groups()['vocab']))
        d[v]['stable']=sum(data[i,'original']['answer']==x[i,'on'][v]['reply'] for i in groups()['vocab'])
    out['controlled']=d
    write(results/'surface.json',out);lines(results/'surface_examples.jsonl',list(details.values()))
    print(d)
if __name__=='__main__':run()
