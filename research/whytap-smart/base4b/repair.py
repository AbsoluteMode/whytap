"""Diagnostic only. Normalize a narrow set of redundant delimiters.
Never select a target, infer missing text, or relax the Swift edit checks.
"""
import json,re
def normalize(text):
    text=text.strip()
    try:
        value,end=json.JSONDecoder().raw_decode(text)
    except ValueError:
        return text
    if text[end:].strip() not in ('',']','}'):return text
    if not isinstance(value,list):return text
    if len(value)==1 and isinstance(value[0],dict):
        obj=value[0]
        if set(obj) not in ({'action','changes','append'},{'action','changes','addition'}):return text
        value=[obj['action'],obj['changes'],obj.get('append',obj.get('addition'))]
    if len(value)!=3:return text
    if not isinstance(value[0],str) or not isinstance(value[1],list) or not isinstance(value[2],str):return text
    return json.dumps(value,ensure_ascii=False,separators=(',',':'))

def archived():
    from bench import S,read,replay,compact,Path,Counter
    z=[x for x in read(S/'reports/public.jsonl') if x['group']=='live' and x['version']=='base']
    rows={r['idx']:r for r in read(S/'extended_key.private') if r['group']=='live'}
    original=replay([dict(rows[x['id']],answer=x['answer']) for x in z],True)
    result=replay([dict(rows[x['id']],answer=normalize(x['answer']) if orig['action']=='rejected' else x['answer']) for x,orig in zip(z,original)],True)
    public=[]
    for x,orig,y in zip(z,original,result):
        r=rows[x['id']]
        def success(rec):return rec['action']==r['target'][0] and rec.get('text')==r['expected']
        assert orig['action']==x['action'] and success(orig)==x['exact'] and not x['truncated']
        valid=orig['action']=='rejected' and y['action']!='rejected'
        if valid:print(x['id'],r['lang'],r['target'][0],y['action'],success(y))
        public.append(dict(id=x['id'],original=orig['action'],normalized=y['action'],original_exact=success(orig),new_exact=success(y),changed=valid))
    print(len(z),'valid corrections',sum(x['changed'] for x in public),'exact',sum(x['original_exact'] for x in public),sum(x['new_exact'] for x in public))
    Path('edit-replay.json').write_text(compact(public))
if __name__=='__main__':archived()
