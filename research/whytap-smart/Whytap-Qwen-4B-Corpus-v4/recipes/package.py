from assemble import *
import shutil
def message(m):return ''.join('<|im_start|>'+b['role']+'\n'+b['content']+'<|im_end|>\n' for b in m)+'<|im_start|>assistant\n<think>\n\n</think>\n\n'
def usage():
    totals={}
    for v in vendors:
        a=[read(p) for p in (P/'bulk'/v).glob('*.out')]+load(P/(v+'.out'))[1:]
        cost=sum((r['usage']['input_tokens']*2+r['usage']['output_tokens']*10)*1e-6 for r in a if r.get('usage'))
        totals[v]=dict(model=Counter(r.get('model','error') for r in a),estimateUSD=round(cost,3),status=Counter(str(r.get('status','OK')) for r in a))
    return totals
def controls():
    rows=load(P/'canary.jsonl')
    for v in vendors:
        labels=sum((codes(read(p)['answer'],16) for p in sorted((P/'bulk'/v).glob('control*.out'))),[])
        assert len(rows)==len(labels)
        for r,c in zip(rows,labels):r[v]=c
    return rows
def auditrows(rows,marks,result):
    recs=[];bad=[]
    for r in rows:
        k=r['id'];v=result[k]
        entry=dict(id=k,**v)
        note=marks.get(k) or marks.get(r.get('pair'))
        if note:entry['check']=note
        recs.append(entry)
        if v['reason']:bad.append(dict(record=r,**entry))
    save(A/'decisions.jsonl',recs)
    dump(A/'excluded.json',bad)
    dump(A/'controls.json',controls())
def quality(rows,rs,marks,result):
    return dict(parsed=len(rows),new=sum(not previous(r) for r in rows),staticOk=sum(x['sonnet'] is not None for x in result.values()),manual=len(marks),
        votes=Counter(str(x['sonnet']=='OK')+'_'+str(x['sol']=='OK') for x in result.values() if x['sol'] and x['sonnet']),
        accepted=stats(rs),train=stats([r for r in rs if r['split']=='train']),test=stats([r for r in rs if r['split']=='test']),
        holdoutScenes=sorted(heldset()),exclusions=Counter(x['reason'] for x in result.values() if x['reason']),
        usage=usage(),generators=Counter(r['origin'] for r in rows),primary=sum(r['id'].startswith('g') for r in rows),
        extraPairs=sum(bool(r.get('pair')) for r in rows)//2)
def tokencheck(rows,reqs):
    from tokenizers import Tokenizer
    tok=Tokenizer.from_file(os.environ['TOK']+'/tokenizer.json')
    stats=[]
    for r,q in zip(rows,reqs):
        p=tok.encode(message(q['messages']),add_special_tokens=False).ids
        y=tok.encode(q['target'],add_special_tokens=False).ids
        assert tok.decode(y)==q['target'] and p[-4:]==[248068,271,248069,271] and 248046 not in y
        assert len(p)+len(y)<4300 and len(p)<4040 and y
        stats.append(dict(id=r['id'],prompt=len(p),response=len(y),task=r['task'],split=r['split']))
    save(A/'lengths.jsonl',stats)
    return {t:dict(maxPrompt=max(r['prompt'] for r in stats if r['task']==t),maxTarget=max(r['response'] for r in stats if r['task']==t),overInferenceCap=sum(r['response']+1>(240 if t=='smart' else 144) for r in stats if r['task']==t)) for t in ['smart','edit']}
def extra_review(rs,verdict,marks):
    for f in sorted(P.glob('blind?.tsv')):
        lines=[l.split('\t',2) for l in f.read_text().splitlines() if l.strip()]
        key=load(f.with_suffix('.jsonl'))
        assert {k[0] for k in lines}=={r['id'] for r in key} and len(key)==len(lines)
        for l in lines:
            k,c=l[:2];marks[k]=dict(verdict=c,note=l[2] if len(l)==3 else '-',sample='blind')
            if c!='OK':verdict[k]['reason']='blind_review'
def main(final):
    rows,marks,verdict=sample_checks()
    assert len(rows)==len(identifiers(rows))
    if final:
        assert len(marks)==557
        assert all(sum(1 for z in verdict.values() if z[v] is not None)==6477 for v in vendors)
        assert not any(z[v]=='FAIL' for z in verdict.values() for v in vendors)
    extra_review(rows,verdict,marks)
    rs=split(rows,verdict)
    stats0=quality(rows,rs,marks,verdict)
    assert not check(rs)
    allreq=[]
    keep=['id','task','lang','mode','vocab','raw','target','live','previous','precedingCommand','speech','expected','origin','scene','pair','scenario','app','family','split','replay']
    rs=[{k:r[k] for k in keep if k in r} for r in rs]
    rs.sort(key=lambda r:r['id'])
    random.Random(160142).shuffle(rs)
    for r,z in zip(rs,swift(rs)):
        allreq.append(dict(id=r['id'],split=r['split'],messages=z['messages'],target=text(r)))
    assert len({compact(z['messages']) for z in allreq})==len(allreq)
    assert not {compact(z['messages']) for z in allreq}&{compact(m) for _,_,_,m in thaw(P/'eval.in.gz')}
    stats0['lengths']=tokencheck(rs,allreq)
    if final:
        auditrows(rows,marks,verdict)
        for t in ['smart','edit']:
            d=OUT/t;d.mkdir(exist_ok=True)
            for s in ['train','test']:
                pairs=[(r,q) for r,q in zip(rs,allreq) if r['task']==t and r['split']==s]
                save(d/(s+'.jsonl'),[r for r,q in pairs])
                save(d/(s+'.messages.jsonl'),[q for r,q in pairs])
        dump(A/'summary.json',stats0)
    print('quality',stats0['parsed'],len(rs),stats0['train']['count'],stats0['test']['count'])
    print(stats0['lengths'])
    print(stats0['usage'])
if __name__=='__main__':main('final' in sys.argv)
