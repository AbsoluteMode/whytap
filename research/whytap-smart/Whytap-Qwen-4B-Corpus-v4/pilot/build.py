from prepare_eval import *
import subprocess,random,collections,unicodedata
D=Path(os.environ['PRIOR'])
PASS='<WHYTAP_PASS>'
def pack(o):return json.dumps(o,ensure_ascii=False,separators=(',',':'))
def save(path,rows):path.write_text(''.join(pack(r)+'\n' for r in rows))
def swift(rows,score=False):
    r=subprocess.run([str(P/'replay')]+(['score'] if score else []),input=pack(rows).encode(),stdout=subprocess.PIPE,check=True)
    s=list(map(json.loads,r.stdout.splitlines()))
    assert len(s)==len(rows)
    return s
def norm(x):return ' '.join(re.findall(r'\w+',unicodedata.normalize("NFKC", x).casefold().replace('ё','е')))
def grams(x):
    w=norm(x).split()
    return {tuple(w[i:i+8]) for i in range(len(w)-7)}
def text(r):return r['target'] if r['task']=='smart' else pack(r['target'])
def inputs(r):
    if r['task']=='smart':return norm(r['raw'])
    return tuple(pack(r.get(k)) for k in ('previous','speech','mode','lang','precedingCommand','vocab'))
def check(task,rows):
    held=[r for r in thaw(P/'eval.key.gz') if r['task']==task]
    hi={inputs(r) for r in held}
    assert len(rows)==len(set(inputs(r) for r in rows))
    assert not hi.intersection(map(inputs,rows))
    if task=='edit':
        gold=swift([dict(r,answer=text(r)) for r in rows],True)
        fail=[(i,r['target'][0],g['action']) for i,(r,g) in enumerate(zip(rows,gold)) if (g['action'],g.get('text'))!=(r['target'][0],r['expected'])]
        print('native target mismatches',len(fail),fail[:8])
        assert not fail and all(r['live'] for r in rows)
    else:
        testgrams=set.union(*(grams(r['raw']) for r in held))
        overlaps=[(i,r['family']) for i,r in enumerate(rows) if grams(r['raw'])&testgrams]
        assert not overlaps,overlaps
    reqs=[]
    for i,(r,m) in enumerate(zip(rows,swift(rows))):
        assert r['task']==task and text(r).strip()
        reqs.append(dict(id=task+'-'+str(i),split='train',messages=m['messages'],target=text(r)))
    assert not {pack(r['messages']) for r in reqs}&{pack(m) for _,_,_,m in thaw(P/'eval.in.gz')}
    if task=='smart':
        pilot=load(A/'smart/continuation.jsonl')
        mismatches=[i for i,(n,r) in enumerate(zip(pilot,reqs)) if n['messages']!=r['messages'] or n['target']!=r['target']]
        assert not mismatches,mismatches[:10]
    save(V/task/'train.jsonl',rows);save(V/task/'continuation.jsonl',reqs)
    freeze(P/(task+'.gz'),reqs)
    print(task,len(rows),collections.Counter(r['origin'] for r in rows),collections.Counter(r['lang'] for r in rows))
def smart():
    rows=load(A/'smart/train.jsonl')
    for origin in ['structure','sonnet','sol','neon']:
        file=P/(origin+'.jsonl')
        if not file.exists():continue
        for r in load(file):
            rows.append(dict(r,origin=origin,task='smart',lang='ru',kind='pass' if r['target']==PASS else ('list' if '\n- ' in r['target'] else 'dictation')))
    reserve=set(map(norm,json.loads((P/'reserved.json').read_text())))
    prior=load(D/'smart/train.jsonl')
    rng=random.Random(43883)
    for r in prior:
        if r['kind']!='list':continue
        t=r['target']
        if ':' not in t:
            assert t.startswith('Надо купить для ужина')
            t='На ужин надо купить: лосося, спаржу, лимон, оливковое масло и крупную соль.'
        head,body=t.rstrip('.').split(':',1)
        parts=re.split(r',?\s+(?:и|and|und|et|y|e)\s+|,\s*',body.strip())
        assert 3<=len(parts)<=6 and all(parts),(head,parts)
        t=head+':\n\n'+'\n'.join('- '+s[0].upper()+s[1:]+'.' for s in parts)
        rows.append(dict(r,target=t,origin='reformatted'))
    used={inputs(r) for r in rows}
    for l in ['ru','en','fr','de','es','pt']:
        available=[r for r in prior if r['lang']==l and not reserve.intersection(map(norm,r.get('vocab',[])))]
        pool=sorted(set(v for r in available for v in r.get('vocab',[]) if v.isalnum() and len(v)>4))
        rng.shuffle(available)
        def pick(n,test,add=False):
            sel=[]
            for r in available:
                if inputs(r) in used or not test(r):continue
                if add and len(sel)%2==0:
                    choices=[v for v in pool if norm(v) not in norm(r['raw']+' '+r['target'])]
                    r=dict(r,vocab=rng.sample(choices,4))
                used.add(inputs(r));sel.append(r)
                if len(sel)==n:break
            assert len(sel)==n,(n,l,len(sel))
            rows.extend(sel)
        pick(10,lambda r:r['target']==PASS and r['origin']!='vocab')
        pick(10,lambda r:r['kind'] in ('restart_long','long_ramble','multi_sentence','negation_caveat','partial_cancel','degree_addr_q') and len(r['raw'].split())>=20,True)
        pick(10,lambda r:r['kind'] in ('self_correction','partial_cancel','negation_caveat','quote','degree_question','repair_name','repair_person','revision') and r['origin']!='vocab')
        pick(5,lambda r:r['origin']=='vocab')
    return rows
if __name__=='__main__':
    check('edit',load(P/'edit4.jsonl'))
    check('smart',smart())
