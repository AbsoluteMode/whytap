from risks import *
from prepare_eval import V
from collections import defaultdict, Counter
import math,functools
R=V.parent/'Whytap-Qwen-4B-Corpus-v4'
A=R/'audit';OUT=R/'data'
def dump(f,obj):f.write_text(json.dumps(obj,ensure_ascii=False,indent=2)+'\n')
def identifiers(rows):return {r['id'] for r in rows}
def manual():
    issues={};marks={}
    for s,n in [('qa',4),('duo',6)]:
        for i in range(n):
            key=P/(s+str(i)+'.tsv')
            base=load(key.with_suffix('.jsonl'))
            ids=[r[0] if isinstance(r,list) else r['id'] for r in base]
            parts=[q.split('\t',2) for q in key.read_text().splitlines() if q]
            assert len(ids)==len(parts) and set(ids)=={q[0] for q in parts},key
            for z in parts:
                k,c=z[:2]; note=z[2] if len(z)==3 else '-'
                assert k not in marks
                marks[k]={'verdict':c,'note':note}
                if c!='OK':issues[k]=c
    return marks,issues
@functools.lru_cache(None)
def heldset():
    rng=random.Random(582077)
    ids=[rng.choice(list(range(i,240,20))) for i in range(20)]
    ids+=rng.sample(sorted(set(range(240))-set(ids)),4)
    return set(ids)
def fold(r):return 'test' if r.get('scene') in heldset() else 'train'
def fingerprint(r):return norm(source(r)+' '+(r.get('precedingCommand') or ''))
def previous(r):return 'scene' not in r and r['origin'] not in ('structure','sonnet','sol','neon','v4_synthetic')
def sample_checks():
    rows=pending()
    marks,issues=manual()
    errors={**read(D/'rejects.json'),**read(D/'pruned.json')}
    scores={v:reviews(v)[0] for v in vendors}
    dups=set(); prior8=set()
    for task in ('smart','edit'):
        for r in load(Path(os.environ['PRIOR'])/(task+'/train.jsonl')):
            dups.add(norm(source(r)));prior8.update(grams(source(r)))
    result={};invalid_pairs=set()
    for r in rows:
        k=r['id'];p=r.get('pair')
        code=errors.get(k)
        if code and p:invalid_pairs.add(p)
        if 'scene' in r and (norm(source(r)) in dups or fold(r)=='test' and grams(source(r))&prior8):code='prior_overlap'
        if k in ('g024s_06','g024s_08'):code='missing_context'
        if p in issues or k in issues:code=code or 'independent'
        if not code and any(scores[v].get(k,'')!='OK' for v in vendors):code='review'
        result[k]=dict(split=fold(r),sonnet=scores['sonnet'].get(k),sol=scores['sol'].get(k),reason=code)
    for r in rows:
        if r.get('pair') in invalid_pairs and r['id'] not in errors:result[r['id']]['reason']='paired_technical'
    return rows,marks,result

def split(rows,result):
    groups=defaultdict(list)
    for r in rows:
        if r.get('pair'):groups[r['pair']].append(r)
    def paircheck():
        for p,items in groups.items():
            assert len(items)==2 and len({fold(r) for r in items})==1
            if any(result[r['id']]['reason'] for r in items):
                for r in items:
                    if not result[r['id']]['reason']:result[r['id']]['reason']='partner'
    paircheck()
    seen=set();train8=set();trdocs=set();index=defaultdict(set);grams_by_id={}
    for r in sorted(rows,key=lambda a:(fold(a)=='test',a['id'])):
        rec=result[r['id']]
        if rec['reason']:continue
        f=fingerprint(r)
        if f in seen:rec['reason']='duplicate';continue
        g=grams(source(r));doc=norm(source(r))
        if fold(r)=='test' and (g&train8 or doc in trdocs):
            rec['reason']='overlap';continue
        if r['task']=='smart':
            words=doc.split()
            tri=set(zip(words,words[1:],words[2:]))
            if len(tri)>3:
                cand=Counter(j for x in tri for j in index[x])
                if any(c/(len(tri)+len(grams_by_id[j])-c)>=.72 for j,c in cand.items()):
                    rec['reason']='near_duplicate';continue
                for x in tri:index[x].add(r['id'])
                grams_by_id[r['id']]=tri
        if fold(r)=='train':train8.update(g);trdocs.add(doc)
        seen.add(f)
    paircheck()
    return [dict(r,split=fold(r),replay=previous(r)) for r in rows if not result[r['id']]['reason']]
def stats(rows):
    a=[r for r in rows if r['task']=='smart'];b=[r for r in rows if r['task']=='edit']
    return dict(count=len(rows),replay=sum(r['replay'] for r in rows),languages=Counter(r['lang'] for r in rows),origins=Counter(r['origin'] for r in rows),
     smart=dict(count=len(a),long40=sum(len(r['raw'].split())>=40 for r in a),long80=sum(len(r['raw'].split())>=80 for r in a),vocab=sum(bool(r['vocab']) for r in a),
      longVocab=sum(bool(r['vocab']) and len(r['raw'].split())>=40 for r in a),passCount=sum(r['target']==PASS for r in a),
      bullets=sum(len(re.findall(r'(?m)^- ',r['target']))>=3 for r in a),numbered=sum(len(re.findall(r'(?m)^\d+[.)] ',r['target']))>=3 for r in a),
      paragraphs=sum('\n\n' in r['target'] and not re.search(r'(?m)^(-|\d+[.)]) ',r['target']) for r in a),compact=sum('\n' not in r['target'] and r['target']!=PASS for r in a),pairs=sum(bool(r.get('pair')) for r in a)//2),
     edit=dict(count=len(b),modes=Counter(r['mode'] for r in b),actions=Counter(r['target'][0] for r in b),history=sum(bool(r.get('precedingCommand')) for r in b),
      vocab=sum(bool(r['vocab']) for r in b),pairs=sum(bool(r.get('pair')) for r in b)//2))
if __name__=='__main__':
    rows,marks,verdict=sample_checks();rs=split(rows,verdict)
    print('in',len(rows),'manual',len(marks),'out',len(rs),Counter(r['reason'] for r in verdict.values()))
    print(stats(rs))
