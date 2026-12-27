from pack_data import *
from pathlib import Path
import collections
def reason(c,r):
    if r['valid']:return 'accepted'
    try:
        msg=json.loads(r['answer'])
        if r['truncated']:return 'truncated'
        if len(msg)!=3 or not isinstance(msg,list):return 'invalid_shape'
        tag,patches,tail=msg
        if tag=='both' and not tail:return 'empty_both_tail'
        if not isinstance(patches,list):return 'invalid_shape'
        for pair in patches:
            if not isinstance(pair,list) or len(pair)!=2:return 'invalid_shape'
            quote=pair[0]
            cnt=c['previous'].count(quote)
            if cnt>1:return 'nonunique_quote'
            if not cnt:return 'speech_only' if quote in c['speech'] else 'missing_quote'
    except Exception:return 'invalid_json'
    return 'other'
_,idx=datasets(False,False)
base=Path('mac_results')
if not base.exists():base=Path('results')
for f in ('base.evaluated','lora.evaluated','edit.preview'):
    if not (base/f).exists():continue
    rows=[r for r in read(base/f) if r['task']=='edit']
    print(f,len(rows),Counter(reason(idx[r['id']],r) for r in rows))
    print(Counter(r['decoder'] for r in rows))
for task in ('smart','edit'):
    rows=[r for r in read('train.jsonl') if r['task']==task]
    print(task,Counter(r.get('mode','smart') for r in rows))
    if task=='edit':
        print('previous with embedded newline',sum('\n' in r['previous'] for r in rows))
        print('previous with a repeated substantive word',sum(any(n>1 and len(w)>=4 for w,n in Counter(norm(r['previous']).split()).items()) for r in rows))
