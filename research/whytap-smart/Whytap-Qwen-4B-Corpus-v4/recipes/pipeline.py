from screen import *
import random,sys,time
D=P/'batches'
D.mkdir(exist_ok=True)
def bank():
    from prepare_eval import V
    for task in ('smart','edit'):
        for i,r in enumerate(load(V/task/'train.jsonl')):
            yield dict(r,vocab=r.get('vocab',[]),id=f'pilot{task[0]}{i:04d}')
def enqueue(rows,j):
    name=f'r{j:04d}'
    save(D/(name+'.jsonl'),rows)
    for k,v in enumerate(vendors):
        shuffled=rows.copy()
        random.Random(26177+j*2+k).shuffle(shuffled)
        (D/(name+'.'+v)).write_text(compact([r['id'] for r in shuffled]))
        put(v,name,audit(shuffled,k),5000 if k==0 else 2400)
def reviews(v):
    verdicts={};bad=[]
    for f in sorted((P/'bulk'/v).glob('r*.out')):
        ids=read(D/(f.stem+'.'+v))
        answers=codes(read(f).get('answer',''),len(ids))
        if 'FAIL' in answers:bad.append(f.stem)
        for i,c in zip(ids,answers):
            assert i not in verdicts
            verdicts[i]=c
    return verdicts,bad
def status():
    for v in vendors:
        a,b=reviews(v)
        q=P/'bulk'/v
        print(v,'generation',len(list(q.glob('g*.out'))),'review',len(list(q.glob('r*.out'))),'of',len(list(q.glob('r*.job'))),len(a),Counter(a.values()),'malformed',len(b))
    if (D/'summary.json').exists():print(read(D/'summary.json'))
def run():
    assert not list(D.glob('r*.jsonl'))
    rng=random.Random(277810)
    seen=set();rows=[];static={};j=0;total=[]
    items=list(files())+[(0,'all','pilot','pilot')]
    while len(seen)<len(items):
        add=[]
        for i,t,v,n in items:
            if n in seen:continue
            val=list(bank()) if v=='pilot' else sourcebatch(i,t,v,n)
            if val is not None:
                seen.add(n)
                add.extend(val)
        if not add and len(seen)<len(items):
            time.sleep(5)
            continue
        rejects=check(add)
        total.extend(add);static.update(rejects)
        rng.shuffle(add)
        rows.extend(r for r in add if r['id'] not in rejects)
        while len(rows)>=16 or (len(seen)==len(items) and rows):
            enqueue(rows[:16],j);rows=rows[16:];j+=1
        (D/'summary.json').write_text(compact(dict(jobs=len(seen)-1,parsed=len(total),failed=len(static),batches=j)))
        (D/'rejects.json').write_text(compact(static))
        save(D/'all.jsonl',total)
        print(len(seen),len(total),len(static),j,flush=True)
    (D/'done').touch()
if __name__=='__main__':
    if 'go' in sys.argv:run()
    else:status()
