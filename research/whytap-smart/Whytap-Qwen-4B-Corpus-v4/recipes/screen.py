from critique import *
from build import norm,grams,swift,load,save,thaw,PASS,text
from collections import Counter
import unicodedata
held=thaw(P/'eval.key.gz')+load(P/'canary.jsonl')
reserve=set(map(norm,read(P/'reserved.json')))
source=lambda r: r['raw'] if r['task']=='smart' else r['previous']+' '+r['speech']
protected={norm(source(r)) for r in held}
protected8=set.union(*(grams(source(r)) for r in held))
def parse(t,i,v,n,l):
    z=json.loads(l)
    assert isinstance(z,list) and type(z[0]) is int and 1<=z[0]<=10
    j=z[0]-1
    lang,sp=plan(t,i)
    k,mode,act,_=sp[j]
    r=dict(id=f'{n}_{j+1:02d}',task=t,origin=v,scene=i,scenario=k,lang=lang)
    if t=='smart':
        _,raw,vocab,target=z
        assert isinstance(raw,str) and isinstance(target,str) and raw.strip() and target.strip()
        r.update(raw=raw,vocab=vocab,target=target)
    else:
        _,prev,speech,pc,vocab,target,expected=z
        assert all(isinstance(s,str) and s.strip() for s in (prev,speech,expected))
        assert pc==None or isinstance(pc,str) and pc.strip()
        assert isinstance(target,list) and len(target)==3 and type(target[0])==str and isinstance(target[1],list) and type(target[2])==str
        r.update(previous=prev,speech=speech,live=True,mode=mode,precedingCommand=pc,vocab=vocab,target=target,expected=expected)
    assert isinstance(vocab,list) and len(vocab)<=12 and all(isinstance(w,str) and w.strip() and len(w)<100 for w in vocab)
    return r
def rule(r):
    s=source(r)
    if norm(s) in protected or protected8&grams(s):return 'held_overlap'
    if any(w in s for w in ('<WHYTAP_','<|im_','<think>','</transcript>')):return 'marker'
    if any(c in compact(r) for c in ['\u200b','\ufffd','\u00ad','\u202e','\u202d']):return 'unicode'
    if reserve.intersection(map(norm,r['vocab'])):return 'reserved'
    if len(set(map(norm,r['vocab'])))!=len(r['vocab']):return 'duplicate_vocab'
    if r['lang']=='ru' and len(re.findall('[а-яё]',s.lower()))<3:return 'language'
    if r['lang']!='ru' and len(re.findall('[а-яё]',s.lower()))>0.3*len(s):return 'language'
    t=r['target']
    if r['task']=='smart':
        if t==s:return 'pass_required'
        if t!=PASS and (PASS in t or not norm(t) or '<think>' in t):return 'marker'
        if t.strip()!=t or s.strip()!=s:return 'whitespace'
        if t!=PASS and re.search(r'(?m)^#{1,4} |\*\*|\x60{3}',t):return 'format'
        if len(norm(s))>100 and len(norm(t))<len(norm(s))*.26 and t!=PASS:return 'too_short'
        if t!=PASS and len(norm(t))>max(65,len(norm(s))*1.65):return 'too_long'
        if t!=PASS and any(c in t and c not in s for c in '₽$€£¥%') and not re.search(r'руб|доллар|евро|процент|euro|cent|dollar|reai|real|rubl|percent|prozent|peso|porcent|фунт',s,re.I):return 'unit'
        if t!=PASS and s.endswith('?') and '?' not in t:return 'question'
    else:
        a,p,x=t
        if a not in ['append','edit','wait','none','both']:return 'action'
        if a in ('wait','none') and (x or p or r['expected']!=r['previous']):return 'idle'
        if a=='edit' and (not p or x or r['expected']==r['previous']):return 'edit'
        if a=='both' and (not p or not x or PASS in x):return 'both'
        if a=='append' and (p or (r['mode']=='fast' and x) or (r['mode']=='smart' and (not x or x==r['speech']))):return 'append'
        if p:
            if p[0]=='rewrite':
                if a!='edit' or len(p)!=2 or not isinstance(p[1],str):return 'rewrite'
            else:
                ranges=[]
                for b in p:
                    if not isinstance(b,list) or len(b)!=2 or not all(isinstance(w,str) for w in b):return 'patch'
                    old,new=b
                    if old==new or not old or r['previous'].count(old)!=1:return 'quote'
                    start=r['previous'].index(old);end=start+len(old)
                    if any(start<j and i<end for i,j in ranges):return 'overlap'
                    ranges.append((start,end))
    return None
def check(rows):
    rejects={};pending=[]
    for r in rows:
        err=rule(r)
        if err:rejects[r['id']]=err
        elif r['task']=='edit':pending.append(r)
    if pending:
        for r,q in zip(pending,swift([dict(r,answer=text(r)) for r in pending],True)):
            if (r['target'][0],r['expected'])!=(q.get('action'),q.get('text')):rejects[r['id']]='swift'
    return rejects
def sourcebatch(i,t,v,n):
    p=P/'bulk'/v/(n+'.out')
    if not p.exists():return None
    data=read(p)
    rows=[];seen=set()
    for line in data.get('answer','').splitlines():
        try:r=parse(t,i,v,n,line)
        except (ValueError,TypeError,IndexError,AssertionError,KeyError):continue
        if r['id'] in seen:continue
        rows.append(r);seen.add(r['id'])
    return rows
if __name__=='__main__':
    rows=[r for a in files() for r in sourcebatch(*a) or []]
    err=check(rows)
    print(len(rows),Counter(err.values()),Counter((r['lang'],r['task']) for r in rows if r['id'] not in err))
