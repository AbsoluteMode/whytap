"""Verify second-pass accounting and export synthetic responses only."""
from bench import *
from meaning import assisted

def run():
    rows,meta=loadgz(D/'smart2.key.gz')
    by={r['idx']:r for r in rows}
    initial={x['idx']:x for x in loadgz(D/'smart1.scored.gz') if x['variant']=='base'}
    msg=messages(rows)
    built={x['id']:x for x in loadgz(D/'smart2.in.gz')}
    raw={x[0]:x[1:] for x in loadgz(D/'smart2.out.gz')}
    merged={(x['idx'],x['variant']):x for x in loadgz(D/'smart2.scored.gz')}
    assert len(merged)==3*len(rows)==249 and len(raw)==len(built)==166
    for i,kind,k in meta:
        origin=msg[i]
        m=assisted(origin,initial[i]['text'] if kind=='review' else None)
        assert m==built[k]['messages'] and initial[i]==merged[i,'base']
        content=m[1]['content'];source=origin[1]['content']
        assert content.endswith(source[source.index('<transcript>\n'):])
        if by[i].get('vocab'):assert json.loads(content.split('\n\n')[0][7:])==by[i]['vocab']
        text,n,t,cut=raw[k]
        x=merged[i,kind]
        assert x['answer']==text.strip() and cut==x['truncated']
        assert (n+(initial[i]['inp'] if kind=='review' else 0), t+(initial[i]['out'] if kind=='review' else 0))==(x['inp'],x['out'])
    export=[]
    for r in rows:
        if r['group']!='structure':continue
        i=r['idx']
        export.append({'source':r,'outputs':{v:{k:merged[i,v][k] for k in ('answer','text','truncated','inp','out')} for v in ('base','assisted','review')}})
    assert len(export)==24
    Path('structure-round2.jsonl').write_text(''.join(compact(x)+'\n' for x in export))
    part=loadgz(D/'smart1.scored.gz')+[x for x in merged.values() if x['variant']!='base']
    part.extend(x for x in loadgz(D/"conditional.scored.gz") if x["variant"]=="selective")
    data=[]
    import re
    for group,names in [('actual',('real','fresh')),('structure',('structure',))]:
        for v in dict.fromkeys(x['variant'] for x in part):
            sample=[x for x in part if x['group'] in names and x['variant']==v]
            assert len(sample)==(59 if group=='actual' else 24)
            stats=dict(group=group,method=v,n=len(sample),median_input=st.median(x['inp'] for x in sample),median_output=st.median(x['out'] for x in sample),truncated=sum(x['truncated'] for x in sample),changes=sum(x['changed'] for x in sample))
            if group=='structure':
                for k in ('list','paragraph','clean'):
                    subset=[x for x in sample if by[x['idx']][k]]
                    stats[k]=[sum({'list':len(re.findall(r'^\s*(?:[-•*]|\d+[.)])\s+',x['text'],flags=re.M))>=3,'paragraph':'\n\n' in x['text'],'clean':not x['changed']}[k] for x in subset),len(subset)]
            data.append(stats)
            print(compact(stats))
    Path('smart-costs.json').write_text(json.dumps(data,indent=2))
if __name__=='__main__': run()
