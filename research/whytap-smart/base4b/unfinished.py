"""Diagnostic precheck for an unfinished clause in a live stream, before inference.
Never use on final audio. Not an application rule.
"""
import re
_MARKERS={
    'ru':'и а но или чтобы если на в во к ко у для от до под через между за вместо из без при по со с про о об либо',
    'en':'and or but if because the a an to into with for from between instead of',
    'de':'und oder aber wenn weil den dem das ein eine einen mit ohne auf von zu durch für in an statt',
    'fr':'et ou mais si pour sans de des le la les un une par avec en sur à au aux entre',
    'es':'y o pero si que para sin con por entre desde a en de del el la los las un una',
    'pt':'e ou mas se que para sem com por entre em de do da dos das o a os as um uma no na',
}
def incomplete(speech,lang,live):
    if not live or not speech.strip():return False
    s=speech.strip().casefold()
    m=re.search(r'(?:^|\s)([^\W\d_]+)$',s)
    return bool(m and m[1] in _MARKERS.get(lang.split('-')[0],'').split())
def live_answer(speech,lang,live,generate):
    if incomplete(speech,lang,live):return '["wait",[],""]'
    return generate()
def score_offline(row,answer):
    # Evaluate a simulation after the decision. Target and expected are hidden from the guard.
    skipped=incomplete(row['speech'],row['lang'],row['live'])
    if not skipped:return answer
    return dict(answer,action='wait',answer='["wait",[],""]',text=row['previous'],
                exact=row['target'][0]=='wait' and row['expected']==row['previous'],inp=0,out=0,truncated=False)
def evaluate():
    import json
    from pathlib import Path
    root=Path(__file__).resolve().parent
    records=[]
    for group in ('live','transfer','vocab'):
        rows=[json.loads(line) for line in (root/'order-results.jsonl').read_text().splitlines()]
        part=[x for x in rows if x['source']['group']==group]
        for method in part[0]['outputs']:
            for guard in (False,True):
                pairs=[(x['source'],score_offline(x['source'],x['outputs'][method]) if guard else x['outputs'][method]) for x in part]
                waits=[(r,y) for r,y in pairs if r['target'][0]=='wait']
                correct=sum(y['exact'] for r,y in pairs)
                valid_wrong=sum(not y['exact'] and y['action']!='rejected' for r,y in pairs)
                early=sum(y['action'] in ('append','edit','both') and y['text']!=r['previous'] for r,y in waits)
                sessions={r['session'] for r,y in pairs if 'session' in r}
                rec=dict(group=group,method=method,guard=guard,n=len(part),correct=correct,valid_wrong=valid_wrong,
                    waits=len(waits),wait_correct=sum(y['exact'] for r,y in waits),early_changes=early,
                    skipped=sum(y['inp']==0 for r,y in pairs),false_alarms=sum(y['inp']==0 and r['target'][0]!='wait' for r,y in pairs),
                    perfect=sum(all(y['exact'] for r,y in pairs if r.get('session')==s) for s in sessions))
                records.append(rec)
                if group!='vocab':print(group,method,guard,correct,valid_wrong,rec['wait_correct'],early,rec['skipped'],rec['false_alarms'],rec['perfect'])
    (root/'unfinished-metrics.json').write_text(json.dumps(records,indent=2))
if __name__=='__main__':evaluate()
