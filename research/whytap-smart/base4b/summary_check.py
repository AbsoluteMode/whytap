"""Verify aggregate Smart decisions, Edit scores and the paired ceilings offline."""
import json,statistics
from pathlib import Path
P=Path(__file__).resolve().parent
def read(name):return json.loads((P/name).read_text())
def rows(name):return [json.loads(x) for x in (P/name).read_text().splitlines() if x.strip()]
def public_flags():
    from bench import D,loadgz
    cases={r['idx']:r for r in loadgz(D/'smart2.key.gz')[0]}
    flags={}
    for i,r in cases.items():
        labels=[]
        if r['group']=='structure':
            labels.append('structure')
            if r.get('list'):labels.append('lists')
        else:
            labels+=['all_real','clean_real' if r['target']=='<WHYTAP_PASS>' else 'edit_required']
            if len(r['raw'].split())>=20:labels.append('long_real')
        flags[i]=dict(groups=labels,changes=[])
    for j in ('smart1','conditional'):
        for x in loadgz(D/(j+'.scored.gz')):
            if x['idx'] in cases and x['changed']:
                c=flags[x['idx']]['changes']
                if x['variant'] not in c:c.append(x['variant'])
    (P/'cohorts.json').write_text(json.dumps(flags,indent=1))
def check_smart():
    flags=read('cohorts.json')
    merged={i:{} for i in flags}
    for t in (1,2):
        grades=read(f'smart{t}-grades.json')
        table=read(f'smart{t}-quality.json')
        assert set(grades)==set(flags)
        for i,scores in grades.items():
            assert t==1 or scores['base']==merged[i]['base']
            merged[i].update(scores)
        for group,methods in table.items():
            ix=[i for i,f in flags.items() if group in f['groups']]
            for method,m in methods.items():
                a=[min(grades[i][method]) for i in ix]
                delta=[sum(grades[i][method])-sum(grades[i]['base']) for i in ix]
                assert len(a)==m['n'] and a.count(4)==m['ready']
                assert m['changed_ready']==sum(x==4 and method in flags[i]['changes'] for x,i in zip(a,ix))
                assert sum(x>=3 for x in a)==m['minor_or_ready']
                assert sum(x<2 for x in a)==m['any_severe']
                assert sum(max(grades[i][method])<2 for i in ix)==m['both_severe']
                assert sum(x>0 for x in delta)==m['wins'] and sum(x<0 for x in delta)==m['losses']
    for group in ('all_real','edit_required','structure'):
        ix=[i for i,f in flags.items() if group in f['groups']]
        ready=sum(any(min(x)==4 for x in merged[i].values()) for i in ix)
        changed=sum(any(min(merged[i][v])==4 for v in flags[i]['changes']) for i in ix)
        print(group, 'cases, best post hoc, changed best post hoc:',len(ix),ready,changed)
    ix=[i for i,f in flags.items() if 'edit_required' in f['groups']]
    s=[(min(merged[i]['base']),min(merged[i]['assisted'])) for i in ix]
    assert sum(a<2<=b for a,b in s)==8 and sum(b<2<=a for a,b in s)==2
    assert sum(a<2 and b==2 for a,b in s)==7
def check_edit():
    for table,values in [('quantitative.json','synthetic-results.jsonl'),('order-metrics.json','order-results.jsonl')]:
        cases=rows(values)
        for entry in read(table):
            if entry.get('task','edit')!='edit':continue
            key=entry['method']
            p=[(x['source'],x['outputs'][key]) for x in cases if x['source']['task']=='edit' and x['source']['group']==entry['group']]
            assert len(p)==entry['n']
            assert entry['valid']==sum(x['action']!='rejected' for r,x in p)
            assert entry['exact']==sum(x['exact'] for r,x in p)
            assert entry['median_input']==statistics.median(x['inp'] for r,x in p)
            if 'sessions' in entry:
                sessions={r['session'] for r,x in p}
                assert len(sessions)==entry['sessions']
                assert entry['perfect']==sum(all(x['exact'] for r,x in p if r['session']==s) for s in sessions)
                for k in ('wait','edit','none','both','append'):
                    a=[x['exact'] for r,x in p if r['target'][0]==k]
                    assert [sum(a),len(a)]==entry[k]
        print('Verified',table)
if __name__=='__main__':check_smart();check_edit()
