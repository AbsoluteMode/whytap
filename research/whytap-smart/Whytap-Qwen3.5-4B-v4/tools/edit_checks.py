from assess import *
def kind(r,d):
    if d['truncated']:return 'truncated'
    if not d['valid']:
        try:x=json.loads(d['reply'])
        except (ValueError,TypeError):return 'json'
        if type(x)==list and len(x)==3 and type(x[1])==list:
            for a in x[1]:
                if type(a)==list and len(a)==2 and type(a[0])==str and a[0]:
                    if r['previous'].find(a[0])==-1:return 'missing_quote'
                    if r['previous'].find(a[0])!=r['previous'].rfind(a[0]):return 'ambiguous_quote'
        return 'rejected_other'
    if d['exact']:return 'exact'
    if not d['actionOK']:return 'action'
    short=lambda w:re.findall(r'\w+',w.casefold())
    if short(r['expected'])==short(d['text']):return 'case_or_punctuation'
    return 'text'
def summary(x):
    out={}
    for g in ['corpus','live','transfer','vocab','legacy','all']:
        ids=[i for (i,c) in x if g=='all' or key[i]['group']==g or g=='legacy' and key[i]['group']!='corpus']
        out[g]={v:Counter(kind(key[i],x[i,'on'][v]) for i in ids) for v in versions}
        print(g,out[g])
    return out
def casebook(x):
    for j in range(2):
        rnd=random.Random(55017+j)
        w=[];m={}
        ids=list(x);rnd.shuffle(ids)
        for i,c in ids:
            r=key[i];z=x[i,c]
            variants=defaultdict(list)
            for v,o in z.items():
                if o['actionOK'] and not o['exact']:variants[o['text']].append(v)
            if not variants:continue
            label='e'+str(len(w)+1)
            a=list(variants.items());rnd.shuffle(a)
            m[label]=[i,[vs for t,vs in a]]
            w.append(dict(case=label,lang=r['lang'],mode=r['mode'],previous=r['previous'],speech=r['speech'],history=r.get('precedingCommand'),vocab=r.get('vocab',[]),action=r['target'][0],reference=r['expected'],options={chr(65+pos):t for pos,(t,vs) in enumerate(a)}))
        rows='edjudge'+str(j)
        lines(P/(rows+'.private'),w);freeze(P/(rows+'.gz'),m)
        print(rows,len(w),sum(len(d['options']) for d in w))
def adjudicated(x):
    labels=defaultdict(list)
    for j in range(2):
        rows='edjudge'+str(j);m=thaw(P/(rows+'.gz'))
        for l in (P/(rows+'.tsv')).read_text().splitlines():
            if not l.strip():continue
            label,g=l.split()
            i,mapping=m.pop(label);assert len(g)==len(mapping) and set(g)<=set('01')
            for answer,vs in zip(g,mapping):
                for v in vs:labels[i,v].append(int(answer))
        assert not m
    def good(i,v):
        z=x[i,'on'][v]
        if z['exact']:return True
        if not z['actionOK']:return False
        assert len(labels[i,v])==2
        return labels[i,v]==[1,1]
    result={}
    for group in ('corpus','live','transfer','vocab','legacy','all'):
        ids=[i for i,c in x if group=='all' or key[i]['group']==group or group=='legacy' and key[i]['group']!='corpus']
        result[group]=metric(ids,good)
    write(P/'edit-equivalence.json',result)
    return result,labels
if __name__=='__main__':
    import sys
    x=scored('edit')
    if 'collect' in sys.argv:print(adjudicated(x)[0])
    else:
        write(P/'edit-errors.json',summary(x))
        casebook(x)
