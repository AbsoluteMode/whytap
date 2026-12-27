from bench import *
def export(jobs):
    stats=[];all_examples=[]
    for job in jobs:
        cases,meta=loadgz(D/(job+'.key.gz'))
        by={r['idx']:r for r in cases}
        records=loadgz(D/(job+'.scored.gz'))
        methods=list(dict.fromkeys(x['variant'] for x in records))
        groups=list(dict.fromkeys((x['task'],x['group']) for x in records))
        for t,g in groups:
            for v in methods:
                part=[x for x in records if x['task']==t and x['group']==g and x['variant']==v]
                if not part:continue
                entry=dict(task=t,group=g,method=v,n=len(part),median_input=st.median(x['inp'] for x in part),median_output=st.median(x['out'] for x in part),truncated=sum(x['truncated'] for x in part))
                for k in ['changed','exact','intent']:
                    if k in part[0]:entry[k]=sum(bool(x[k]) for x in part)
                if t=='edit':
                    entry['valid']=sum(x['action']!='rejected' for x in part)
                    entry['action']=sum(x['action']==by[x['idx']]['target'][0] for x in part)
                    if g in ('live','transfer'):
                        groupids={by[x['idx']]['session'] for x in part}
                        entry.update(sessions=len(groupids),perfect=sum(all(y['exact'] for y in part if by[y['idx']]['session']==s) for s in groupids))
                        for act in ('wait','edit','none','both','append'):
                            a=[x for x in part if by[x['idx']]['target'][0]==act]
                            entry[act]=[sum(x['exact'] for x in a),len(a)]
                if g=='structure':
                    import re
                    for k in ['list','paragraph','clean']:
                        a=[x for x in part if by[x['idx']][k]]
                        entry[k]=[sum({'list':len(re.findall(r'^\s*(?:[-•*]|\d+[.)])\s+',x['text'],flags=re.M))>=3,'paragraph':'\n\n' in x['text'],'clean':not x['changed']}[k] for x in a),len(a)]
                stats.append(entry)
        for r in cases:
            if r['group'] in ('structure','transfer','live','intent','clean','vocab'):
                all_examples.append({'source':r,'outputs':{x['variant']:{k:x[k] for k in ['answer','action','text','exact','intent','truncated','inp','out'] if k in x} for x in records if x['idx']==r['idx']}})
    Path('quantitative.json').write_text(json.dumps(stats,ensure_ascii=False,indent=2))
    Path('synthetic-results.jsonl').write_text(''.join(compact(x)+'\n' for x in all_examples))
    return stats
if __name__=='__main__':
    for x in export(sys.argv[1:]):
        if x['group'] in ('structure','transfer','live','intent','clean','vocab'):print(compact(x))
