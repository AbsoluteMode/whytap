"""Assemble paired Smart / Edit experiments. References remain local."""
import json,sys,os,gzip,hashlib,copy,subprocess,statistics as st
from collections import Counter,defaultdict
from pathlib import Path
import smart_variant as sm, edit_variant as ed
D=Path(os.environ['BENCH_DIR'])
S=Path(os.environ['BENCH_SOURCE'])
def read(p):return [json.loads(x) for x in Path(p).read_text().splitlines() if x.strip()]
def compact(x):return json.dumps(x,ensure_ascii=False,separators=(',',':'))
def savegz(p,x):p.write_bytes(gzip.compress(compact(x).encode(),mtime=0))
def loadgz(p):return json.loads(gzip.decompress(p.read_bytes()))
def replay(rows,score=False):
    data=[{k:v for k,v in x.items() if k in ['raw','task','lang','previous','speech','live','vocab','mode','precedingCommand','answer']} for x in rows]
    z=subprocess.run([str(S/'swift/replay')]+(['score'] if score else []),input=compact(data).encode(),stdout=subprocess.PIPE,check=True)
    ans=[json.loads(line) for line in z.stdout.split(b'\n') if line.strip()]
    assert len(rows)==len(ans)
    return ans
def sessions(sessions,group):
    for s in sessions:
        previous=s['initial'];before=None;applied=[]
        for i,t in enumerate(s['turns']):
            yield dict(t,session=s['id'],step=i,idx=s['id']+'-'+str(i),lang=s['lang'],task='edit',mode=s['mode'],vocab=s.get('vocab',[]),previous=previous,before=before,precedingCommand=' '.join(applied) or None,group=group,live=True)
            if t['target'][0]!='wait':
                applied.append(t['speech'])
                if previous!=t['expected']:before=previous
                previous=t['expected']
def cases():
    cases=[]
    for r in read(S/'extended_key.private'):
        g=r['group']
        if r['task']=='smart' and g in ('real','fresh','vocab','intent','clean','control','raw','old'):
            cases.append(r)
        elif r['task']=='edit' and g=='vocab':
            cases.append(dict(r,live=True))
    for r in read('hold_smart.jsonl'):
        cases.append(dict(r,task='smart',lang='ru',group='structure',idx=r['id'],vocab=['whytap','whycode','qwen']))
    cases.extend(sessions(read(S/'dataset/edit/held_sessions.jsonl'),'live'))
    cases.extend(sessions(read('hold_edit.jsonl'),'transfer'))
    assert len({r['idx'] for r in cases})==len(cases)
    return cases
def messages(cases):
    original=loadgz(S/'extended.gz')
    known={q['id']:q['messages'] for q in original if q['condition']=='on' and q['task']=='smart'}
    edits=[r for r in cases if r['task']=='edit']
    truth=replay([dict(r,answer=compact(r['target'])) for r in edits],True)
    for x,y in zip(edits,truth):
        assert y.get('action')==x['target'][0] and y.get('text')==x['expected'],x['idx']
    a={}
    for r,y in zip(cases,replay(cases)):
        m=known.get(r['idx'],y['messages'])
        if r['task']=='edit':
            assert 'Запись продолжается' in m[0]['content']
        if r.get('vocab'):assert json.loads(m[1]['content'].split('\n\n')[0][7:])==r['vocab']
        a[r['idx']]=m
    return a
def make(r,m,kind):
    if kind=='base':return m
    tool=sm if r['task']=='smart' else ed
    args=[] if tool is sm else [r['previous'],r.get('before')]
    if kind=='tool':return tool.tool_messages(m,*args)
    assert kind in ('prompt','hint','both')
    return tool.variant(m,*args,prompt=kind!='hint',algorithm=kind!='prompt')
def build(job,groups,variants):
    rows=[r for r in cases() if r['group'] in groups]
    if job.startswith('quick'):rows=[r for r in rows if r['task']=='smart' and (r['group']!='structure' or r['id'] not in ['s15','s20'])]
    m0=messages(rows)
    send={};meta=[]
    for r in rows:
        smart=r['task']=='smart'
        msg=m0[r['idx']]
        for kind in variants:
            m=make(r,copy.deepcopy(msg),kind)
            if r.get('vocab'):assert m[1]['content'].split('\n\n')[0]==msg[1]['content'].split('\n\n')[0]
            if smart:assert m[1]['content'].split('<transcript>\n',1)[-1]==msg[1]['content'].split('<transcript>\n',1)[-1]
            cap=240 if r['group'] in ('real','fresh','structure') else 144
            key=hashlib.sha256(compact(m).encode()).hexdigest()[:20]
            send[key]=dict(id=key,task=r['task'],messages=m,cap=cap)
            meta.append([r['idx'],kind,key])
    assert not (D/(job+'.out.gz')).exists()
    savegz(D/(job+'.in.gz'),list(send.values()))
    savegz(D/(job+'.key.gz'),[rows,meta])
    print('inputs',len(rows),'variants',len(meta),'unique',len(send),Counter((r['task'],r['group']) for r in rows))
    for kind in variants:
        for task in ('smart','edit'):
            vals=[len(send[k]['messages'][0]['content']) for _,j,k in meta if kind==j and send[k]['task']==task]
            if vals:print(kind,task,'median instruction chars',st.median(vals))
def score(job):
    rows,meta=loadgz(D/(job+'.key.gz'));by={r['idx']:r for r in rows}
    answers={k:(ans.strip(),p,n,trunc) for k,ans,p,n,trunc in loadgz(D/(job+'.out.gz'))}
    records=[]
    for i,kind,k in meta:
        r=by[i]
        answer,p,n,trunc=answers[k]
        decoder=ed.tool_decode(answer,r['previous']) if kind=='tool' and r['task']=='edit' else answer
        records.append(dict(idx=i,variant=kind,task=r['task'],group=r['group'],answer=answer,decoded=decoder,inp=p,out=n,truncated=trunc))
    edits=[x for x in records if x['task']=='edit']
    checked=replay([dict(by[x['idx']],answer=x['decoded']) for x in edits],True)
    for x,y in zip(edits,checked):
        r=by[x['idx']]
        x.update(action=y['action'],text=y.get('text',''))
        x['exact']=not x['truncated'] and x['action']==r['target'][0] and x['text']==r['expected']
    for x in records:
        if x['task']!='smart':continue
        r=by[x['idx']]
        a=x['answer']; t=r['raw'] if a=='<WHYTAP_PASS>' else a
        target=r.get('target')
        x['text']=t;x['changed']=t!=r['raw']
        if 'must' in r:
            x['intent']=not x['truncated'] and all(s.casefold() in t.casefold() for s in r['must']) and not any(s.casefold() in t.casefold() for s in r['avoid'])
        if target:x['exact']=t==(r['raw'] if target=='<WHYTAP_PASS>' else target) and not x['truncated']
    savegz(D/(job+'.scored.gz'),records)
    for task in ['smart','edit']:
        for kind in dict.fromkeys(y[1] for y in meta):
            pool=[x for x in records if x['variant']==kind and x['task']==task]
            if not pool: continue
            print(task,kind,'median input/output',st.median(x['inp'] for x in pool),st.median(x['out'] for x in pool),'truncated',sum(x['truncated'] for x in pool))
            for g in dict.fromkeys(x['group'] for x in pool):
                items=[x for x in pool if x['group']==g]
                report={k:sum(x[k] for x in items) for k in ['exact','intent','changed'] if k in items[0]}
                if task=='edit':
                    report['rejected']=sum(x['action']=='rejected' for x in items)
                    ids=set(by[x['idx']].get('session') for x in items)
                    if None not in ids:report['perfect']=sum(all(x['exact'] for x in items if by[x['idx']]['session']==s) for s in ids)
                print(g,len(items),report)
if __name__=='__main__':
    if len(sys.argv)==2:score(sys.argv[1])
    else:build(sys.argv[1],sys.argv[2].split(','),sys.argv[3].split(','))
