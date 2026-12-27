"""Verify records and reproduce exact Swift model inputs. No API or inference."""
import argparse,collections,hashlib,json,re,subprocess,tempfile
from pathlib import Path
root=Path(__file__).resolve().parent
def read(p):return list(map(json.loads,p.read_text().splitlines()))
def encode(d):return json.dumps(d,ensure_ascii=False,separators=(',',':'))
def save(path,data,build):
    if build:path.write_text(''.join(encode(x)+'\n' for x in data))
    assert read(path)==data,path.name
def validate(rows):
    by=collections.defaultdict(list)
    for r in rows:
        by[r['family']].append(r)
        v=r['vocab'];raw=r['raw'];y=raw if r['target']=='<WHYTAP_PASS>' else r['target']
        assert r['task']=='smart' and r['lang']=='ru' and raw.strip()==raw and y.strip()==y and raw and y
        assert (r['target']=='<WHYTAP_PASS>')==(r['kind']=='pass')==(y==raw)
        assert not any(t in (raw+y) for t in ('<WHYTAP_','<transcript>','</transcript>'))
        assert 1<=len(v)<=1000 and len(set(t.casefold() for t in v))==len(v)
        assert all(t.strip()==t and '\n' not in t and 1<=len(t)<=50 for t in v)
        assert [x for x in v if x in y]==r['use'] and [x for x in v if x not in y]==r['avoid'],r['id']
        assert r['tags'] and r['check'] and not any('  ' in x for x in (raw,y))
        if 'list' in r['tags']:assert len(re.findall(r'^- ',y,re.M))>=3,r['id']
        if 'topics' in r['tags']:assert '\n\n' in y,r['id']
        for q in re.findall('«([^»]+)»',raw):assert q in y,(r['id'],q)
    for pair in by.values():
        assert len(pair)==2 and pair[0]['vocab']==pair[1]['vocab']
        assert pair[0]['use']!=pair[1]['use']
    return dict(rows=len(rows),pairs=len(by),use=sum(bool(r['use']) for r in rows),no_use=sum(not r['use'] for r in rows),pass_clean=sum(r['kind']=='pass' for r in rows),at_least_20_words=sum(len(r['raw'].split())>=20 for r in rows),lists=sum(bool(re.search(r'^(- |\d+\. )',r['target'],re.M)) for r in rows),multiple_paragraphs=sum('\n\n' in r['target'] for r in rows),multiline=sum('\n' in r['target'] for r in rows),min_vocab=min(len(r['vocab']) for r in rows),max_vocab=max(len(r['vocab']) for r in rows))
def check(build=False):
    a=read(root/'smart/train.jsonl');b=read(root/'smart/test.jsonl')
    assert len(a)==72 and len(b)==28
    assert len(set(r['id'] for r in a+b))==len(a+b)
    canonical=lambda r:re.sub(r'[\W_]+',' ',r['raw'].casefold()).strip()
    assert len(set(map(canonical,a+b)))==len(a+b)
    assert not {r['family'] for r in a}&{r['family'] for r in b}
    terms=lambda data:{s.casefold() for r in data for s in r['vocab']}
    assert terms(a).isdisjoint(terms(b))
    def grams(data):
        return {tuple(t[i:i+8]) for r in data for t in [canonical(r).split()] for i in range(len(t)-7)}
    assert not grams(a)&grams(b)
    report={'train':validate(a),'test':validate(b)}
    jobs=[(r,'train') for r in a]+[(r,c) for r in b for c in ('on','reordered','off')]
    input=[]
    for r,c in jobs:
        vs=r['vocab']
        if c=='off':vs=[]
        if c=='reordered':vs=vs[1:]+vs[:1]
        input.append(dict(raw=r['raw'],app=r['app'],lang=r['lang'],vocab=vs))
    with tempfile.TemporaryDirectory() as d:
        cmd=Path(d)/'smart'
        subprocess.run(['swiftc','-parse-as-library',root/'SmartInput.swift','-o',cmd],check=True)
        data=subprocess.run([cmd],input=encode(input).encode(),stdout=subprocess.PIPE,check=True)
        msgs=[json.loads(line) for line in data.stdout.split(b'\n') if line.strip()]
    assert len(msgs)==len(jobs)
    train=[];test=[]
    for (r,c),x,m in zip(jobs,input,msgs):
        assert [q['role'] for q in m]==['system','user']
        u=m[1]['content']
        assert u.endswith('<transcript>\n'+r['raw']+'\n</transcript>')
        assert u.startswith('Vocab: ')==bool(x['vocab'])
        if x['vocab']:assert json.loads(u.split('\n\n')[0][7:])==x['vocab']
        if x['app']:assert 'Active app: '+x['app']+'\n' in u
        if c=='train':train.append(dict(id=r['id'],split='train',messages=m,target=r['target']))
        else:test.append(dict(id=r['id'],task='smart',condition=c,messages=m))
    assert all(set(r)=={'id','task','condition','messages'} for r in test)
    save(root/'smart/continuation.jsonl',train,build)
    save(root/'eval/requests.jsonl',test,build)
    if build:(root/'stats.json').write_text(json.dumps(report,indent=2)+'\n')
    assert json.loads((root/'stats.json').read_text())==report
    print(report)
    print('Swift input checks',len(msgs),'train',len(train),'evaluation',len(test))
if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--build',action='store_true')
    check(p.parse_args().build)
