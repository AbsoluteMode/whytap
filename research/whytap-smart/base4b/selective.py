"""Conditional reuse of the second reading. No labels or new requests."""
import re
from meaning import support
def needs_review(src,draft):
    if src.strip()==draft.strip():return False
    _,extra=support(src,draft)
    if extra.get('изменилось или исчезло, проверить по смыслу'):return True
    if src.count('?')!=draft.count('?'):return True
    return any(s not in draft for s in extra.get('написания и числа в речи',[]))

def derive():
    from bench import D,loadgz,savegz,Counter
    rows,meta=loadgz(D/'smart2.key.gz')
    ans=loadgz(D/'smart2.scored.gz')
    by={(x['idx'],x['variant']):x for x in ans}
    counters=Counter()
    for r in rows:
        i=r['idx']
        choose=needs_review(r['raw'],by[i,'base']['text'])
        counters['structure' if r['group']=='structure' else 'actual',choose]+=1
        x=by[i,('review' if choose else 'base')]
        ans.append(dict(x,variant='selective',reviewed=choose))
    assert len({(x['idx'],x['variant']) for x in ans})==len(rows)*4
    ids,mapping=loadgz(D/'smart2.keyblind.gz')
    choices={(x['idx'],x['text']):x for x in ans if x['variant']=='selective'}
    for i,letters in mapping.items():
        chosen=[v for v in letters.values() if (i,by[i,v[0]]['text']) in choices]
        assert len(chosen)==1
        chosen[0].append('selective')
    savegz(D/'conditional.key.gz',[rows,meta])
    savegz(D/'conditional.scored.gz',ans)
    savegz(D/'conditional.keyblind.gz',[ids,mapping])
    print(counters)
if __name__=='__main__':derive()
