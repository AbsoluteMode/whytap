from pipeline import *
def inspect(r):
    s=source(r)
    y=r['target'] if r['task']=='smart' else r['expected']
    if y==PASS:return {}
    if r['task']=='edit' and r['target'][0] in ('wait','none'):return {}
    z=norm(s+' '+' '.join(r['vocab']))
    words=norm(y).split()
    hints={}
    if 'scene' in r and r['lang']=='ru':
        leaks=set(norm(W[r['scene']]).split())&set(words)-set(z.split())
        leaks={w for w in leaks if len(w)>=4 and not any(len(w)>=5 and q.startswith(w[:max(4,len(w)-2)]) for q in z.split())}
        if leaks:hints['scene']=sorted(leaks)
    if r['task']=='smart':
        a=norm(r['raw']).split()
        if '«' in s:
            changed=[q for q in re.findall('«([^»]+)»',s) if q not in y]
            if changed:hints['quote']=changed
        if s.count('?')>y.count('?'):hints['question']=True
        if len(a)>20 and len(words)/len(a)<0.51:hints['short']=True
        if r['lang']=='ru':
            if 'не' in a and not set(words).intersection(['не','нет','нельзя','без','отменили','отмени','только','вместо','отмена','передумал','передумала','никаких','никакой','никак','ни']):hints['neg']=True
            for pat in [r'\bесли\b',r'\bпока\b',r'\bтолько\b',r'\b(?:вроде|вероятно|возможно|наверное|кажется|может|не уверен[а]?|похоже|примерно)\b']:
                if re.search(pat,norm(s)) and not re.search(pat,norm(y)):hints['condition']=True
            nontrivial=[w for w in set(words) if len(w)>4 and w[:4] not in z]
            if len(nontrivial)>=4:hints['inference']=sorted(nontrivial)[:10]
        if len(re.findall(r'(?m)^- ',y)) in (1,2):hints['list']=True
        if re.search(r'\d',s):
            missing=set(re.findall(r'\d+',s))-set(re.findall(r'\d+',y))
            if missing:hints['number']=sorted(missing)
    else:
        if r['target'][0]=='edit' and r.get('precedingCommand') and r.get('pair') is None:hints['history']=True
        if r['target'][0]=='both' and r['mode']=='smart' and r['lang']=='ru' and len(r['speech'].split())>22:hints['both']=True
    return hints
def pending():
    rs=load(D/'all.jsonl')
    if (D/'pairs.jsonl').is_file():rs+=load(D/'pairs.jsonl')
    return rs
if __name__=='__main__':
    rs=pending()
    checks={r['id']:inspect(r) for r in rs}
    print(len(rs),Counter(h for a in checks.values() for h in a))
    for k in ('scene','quote','neg','condition'):
        print(k,sum(1 for c in checks.values() if k in c))
