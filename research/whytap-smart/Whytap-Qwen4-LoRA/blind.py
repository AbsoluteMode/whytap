from pathlib import Path
import json, random
import smart
import sys
root=Path(sys.argv[1])
rng=random.Random(631)
records=[]
mapping={}
data=json.loads((root/'comparison.json').read_text())
for row in data['smart']:
    if row['base']['answer']==row['lora']['answer'] and row['base']['result']=='pass':
        continue
    idx=row['id']
    arms=['base','lora']
    rng.shuffle(arms)
    mapping[idx]=arms
    records.append(dict(number=idx,transcript=row['input'].split('\n',1)[1].rsplit('\n',1)[0],A=row[arms[0]]['answer'],B=row[arms[1]]['answer']))
Path('review-answers.json').write_text(json.dumps(mapping))
Path('blind.json').write_text(json.dumps(records,ensure_ascii=False,indent=2))
