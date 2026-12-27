"""Per-row protocol checks, decontamination and editorial review signals."""
from pathlib import Path
from collections import Counter,defaultdict
import re, json, unicodedata, sys, subprocess, hashlib
P='<WHYTAP_PASS>'
def read(p):
    return [json.loads(l) for l in Path(p).read_text().splitlines() if l.strip()]
def write(p,rows):
    Path(p).write_text(''.join(json.dumps(r,ensure_ascii=False,separators=(',',':'))+'\n' for r in rows))
def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()
def norm(s):
    return ' '.join(re.findall(r'\w+',unicodedata.normalize("NFKC",s).casefold()))
def src(r):
    if 'messages' in r:
        v=r['messages'][-1]['content']
        if '<transcript>' in v:return [v.split('<transcript>\n')[1].split('\n</transcript>')[0]]
        r=json.loads(v.rsplit('\n\n',1)[1])
    return [r['raw']] if 'raw' in r else [r['previous'],r['speech']]
def key(r):
    return tuple(map(norm,src(r)))
def grams(parts):
    for part in parts:
        a=part.split()
        for i in range(len(a)-7):yield tuple(a[i:i+8])
def held():
    assert sha('control.jsonl')=='331b4ed9a6a2ced3d5c4665ef0c4b3b4509434f4f4d392ee8645ebcf18f321ae'
    assert sha('test.jsonl')=='da79497361b8aee011e2c52dd75ff5cb37bc162817588c7e92bc2dd3ee100155'
    return sum((read(f) for f in ['control.jsonl','test.jsonl','intent.jsonl','real_private.jsonl','regression_private.jsonl'] if Path(f).is_file()),[])
def main(path,prefix):
    data=read(path)
    subprocess.run([sys.executable,'-B','score_swift.py',path,prefix+'.swift'],check=True)
    byline={x['line']:x for x in read(prefix+'.swift')}
    test=set(map(key,held()))
    testgrams=set(g for k in test for g in grams(k))
    seen=Counter(map(key,data))
    prev=Counter(key(r)[0] for r in data if r['task']=='edit')
    first=Counter((r['lang'],r['task'],tuple(key(r)[-1].split()[:5])) for r in data)
    grades=[]
    for i,r in enumerate(data,1):
        hard=[];warn=[]
        sig=key(r)
        if sig in test:hard.append('heldout')
        if not testgrams.isdisjoint(grams(sig)):warn.append('test_8gram')
        if seen[sig]>1:hard.append('duplicate')
        if first[(r['lang'],r['task'],tuple(sig[-1].split()[:5]))]>5:warn.append('same_prefix')
        if not all(s.strip() and s==s.strip() for s in src(r)):hard.append('input_spacing')
        if any(s in str(r) for s in ['<|im_', '</think>', '<transcript>', '\x00']):hard.append('delimiter')
        t=r['target']
        if r['task']=='edit':
            check=byline[i]
            if not check['passed']:hard.append(check['reason'])
            if prev[sig[0]]>2:warn.append("previous_reuse")
            action,patches,tail=t
            if action=='both' and (not tail or tail==P or (r['mode']=='fast' and tail not in r['speech'])):hard.append('bad_tail')
            if action=='append' and (patches or (r['mode']=='fast')!= (tail=='')):hard.append('append_contract')
            if action=='edit' and tail:hard.append('edit_tail')
            if action=='edit' and not patches:warn.append('noop')
            if patches and patches[0]!='rewrite':
                if any(r['previous'].count(a)!=1 or a==b for a,b in patches):hard.append('bad_quote')
            if not r['expected'].strip():hard.append('empty')
            if action=='append' and tail==r['speech']:warn.append('echo_append')
            x,y=r['speech'],tail
        else:
            assert r['task']=='smart'
            x,y=r['raw'],r['target']
            if t==x:hard.append('echo')
            if not t.strip() or t!=t.strip() or (P in t and t!=P):hard.append('bad_text')
            if t==P and x[0].islower():warn.append('pass_lower')
            if t!=P and len(x)>35 and len(t)<len(x)*.40:warn.append('compressed')
            if t!=P and len(t)>len(x)*1.45+5:warn.append('expanded')
        if y and y!=P:
            if set(re.findall(r'\d+',x)) - set(re.findall(r'\d+',y)):warn.append('removed_digits')
            if set(re.findall(r'\d+',y)) - set(re.findall(r'\d+',x)):warn.append('added_digits')
            neg={'ru':'не нет нельзя ни','en':"not no never cannot don’t don't won't",'fr':'pas jamais sans','es':'no nunca sin','pt':'não nem nunca sem','de':'nicht kein keine nie'}[r['lang']].split()
            if r['task']=='smart' and set(neg).intersection(x.lower().split()) and not set(neg).intersection(norm(y).split()):warn.append('check_negation')
            if re.search(r'\s{2,}|[!?]{3,}|[.,]{2}(?!\.)',y.replace('...','…')):warn.append('punct')
            if r['task']=='smart' and len(sig[0].split())>=5:
                out=norm(y).split()
                if len(set(out)-set(sig[0].split()))>max(1,len(out)*.25):warn.append('novel_words')
        grades.append(dict(line=i,task=r['task'],lang=r['lang'],family=r['family'],score=0 if hard else max(1,100-10*len(warn)),fail=hard,review=warn))
    write(prefix+'.scores.jsonl',grades)
    counts=Counter((r['task'],r['lang']) for r in data)
    print(path,len(data),dict(counts))
    print('fail',sum(bool(s['fail']) for s in grades),Counter(w for s in grades for w in s['fail']))
    print('review',sum(bool(s['review']) for s in grades),Counter(w for s in grades for w in s['review']))
    print('smart words',Counter('short' if n<6 else 'medium' if n<20 else 'long' for r in data if r['task']=='smart' for n in [len(r['raw'].split())]))
if __name__=='__main__':main(*sys.argv[1:])
