from assess import *
def groups():
    k={i:r for i,r in key.items() if r['task']=='smart'}
    core=[i for i in k if personal(k[i])]
    held=[i for i in k if k[i]['group']=='corpus']
    return dict(real=core,needs=[i for i in core if k[i]['target']!=PASS],clean=[i for i in core if k[i]['target']==PASS],
        long_real=[i for i in core if len(k[i]['raw'].split())>=20],corpus=held,corpus_ru=[i for i in held if k[i]['lang']=='ru'],
        long40=[i for i in held if len(k[i]['raw'].split())>=40],corpus_keep=[i for i in held if k[i]['target']==PASS],
        corpus_edit=[i for i in held if k[i]['target']!=PASS],vocab_on=[i for i in held if k[i]['vocab']],paired=[i for i in held if k[i].get('pair')],
        **{g:[i for i in k if k[i]['group']==g] for g in ['structure','pilot','vocab']})
def report(x):
    out={}
    for name,pool in groups().items():
        z=out[name]=dict(valid=metric(pool,lambda i,v:x[i,'on'][v]['valid']),truncated=metric(pool,lambda i,v:x[i,'on'][v]['truncated']),
                 unchanged=metric(pool,lambda i,v:x[i,'on'][v]['keep']))
        z['modelUnchanged']=metric(pool,lambda i,v:x[i,'on'][v]['modelKeep'])
        if name!='structure':z['literal']=metric(pool,lambda i,v:x[i,'on'][v]['exact'])
    def list_type(s):
        return ('bullet' if len(re.findall(r'(?m)^- ',s))>=3 else 'steps' if len(re.findall(r'(?m)^\d+[.)] ',s))>=3 else '')
    structure=groups()['structure'];held=groups()['corpus']
    for name,pool,flag in [
        ('structure_list',[i for i in structure if key[i]['list']],'list'),
        ('structure_topics',[i for i in structure if key[i]['paragraph']],'paragraph'),
        ('corpus_bullets',[i for i in held if list_type(key[i]['target'])=='bullet'],'bullet'),
        ('corpus_steps',[i for i in held if list_type(key[i]['target'])=='steps'],'steps'),
        ('corpus_topics',[i for i in held if '\n\n' in key[i]['target'] and not re.search(r'(?m)^(-|\d+[.)]) ',key[i]['target'])],'paragraph'),
        ('corpus_extra_list',[i for i in held if not list_type(key[i]['target'])],'list')]:
        def fmt(i,v):
            z=x[i,'on'][v]
            if not z['valid']:return False
            t=z['text']
            if flag=='paragraph':return '\n\n' in t
            if flag=='list':return bool(list_type(t))
            return list_type(t)==flag
        out[name]=metric(pool,fmt)
    def vocabOK(i,v,c='on'):
        r=key[i];z=x[i,c][v]
        if not z['valid']:return False
        if r['group']=='pilot':use=r['use'];avoid=r['avoid']
        elif r['group']=='vocab':
            use=[r['use_term']] if r.get('use_term') else []
            avoid=[w for w in r['vocab'] if w not in use]
        else:
            gold=r['raw'] if r['target']==PASS else r['target']
            use=[w for w in r['vocab'] if w in gold and w not in r['raw']]
            avoid=[w for w in r['vocab'] if w not in gold]
        return all(w in z['text'] for w in use) and not any(w in z['text'] for w in avoid)
    pool=groups()['paired'];buckets=defaultdict(list)
    for i in pool:buckets[key[i]['pair']].append(i)
    assert len(buckets)==25 and all(len(b)==2 for b in buckets.values())
    out['vocab_pairs']=metric(list(buckets),lambda j,v:all(vocabOK(i,v) for i in buckets[j]))
    for tag in ['a','b']:out['vocab_pair_'+tag]=metric([i for i in pool if i.endswith(tag)],vocabOK)
    out['vocab_terms']=metric(groups()['vocab'],vocabOK)
    for c in ('on','off','reordered'):
        for name,f in [('all',lambda r:True),('needed',lambda r:bool(r['use'])),('unused',lambda r:not r['use'])]:
            out['pilot_'+c+'_'+name]=metric([i for i in groups()['pilot'] if f(key[i])],lambda i,v:vocabOK(i,v,c))
    out['pilot_order_changed']=metric(groups()['pilot'],lambda i,v:x[i,'on'][v]['text']!=x[i,'reordered'][v]['text'])
    return out
def subjective(s):
    out={}
    for name,pool in groups().items():
        z=out[name]={}
        for label,test in [('ready',lambda a:min(a)==4),('usable',lambda a:min(a)>=3),('risk',lambda a:min(a)<=1),('severe',lambda a:max(a)<=1),('agreement',lambda a:a[0]==a[1])]:
            z[label]=metric(pool,lambda i,v:test(s[i][v]))
        z['rating']={v:round(statistics.mean(statistics.mean(s[i][v]) for i in pool),4) for v in versions}
        z['paired']=pairtest([sum(s[i]['v4'])-sum(s[i]['v3']) for i in pool])
        z['ready_by_judge']={v:[sum(s[i][v][j]==4 for i in pool) for j in (0,1)] for v in versions}
        print(name,len(pool),*[z[m][v] for m in ['ready','usable','severe'] for v in versions],z['paired'])
    return out
def evaluate():
    x=scored('smart');o=report(x)
    write(P/'smart_auto.json',o)
    print('metric n v3 v4 gained lost')
    for k,z in o.items():
        if 'n' in z:print(k,*[z[i] for i in ['n','v3','v4','wins','losses']])
    if len(list(P.glob('set??.tsv')))==6:write(P/'quality.json',subjective(grades()))
if __name__=='__main__':evaluate()
