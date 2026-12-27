"""Replay both versions' decoded answers using only Swift and the public synthetic results."""
import subprocess,tempfile,json
from pathlib import Path
from collections import Counter
folder=Path(__file__).parent
records=[json.loads(l) for l in (folder.parent/'results/synthetic.jsonl').read_text().splitlines()]
with tempfile.TemporaryDirectory() as temp:
    exe=Path(temp)/'replay'
    subprocess.run(['swiftc','-parse-as-library',*sorted((folder/'protocol').glob('*.swift')),'-o',exe],check=True)
    for v in ['v3','v4']:
        a=[dict(item['example'],answer=item[v]['reply']) for item in records]
        txt=json.dumps(a,ensure_ascii=False,separators=(',',':')).encode()
        z=subprocess.run([exe,'score'],input=txt,stdout=subprocess.PIPE,check=True)
        results=list(map(json.loads,z.stdout.splitlines()))
        assert len(records)==len(results)==781
        for row,d in zip(records,results):
            assert row[v]['action']==d['action'] and row[v]['text']==d.get('text',''),row['example']['idx']
            if row['example']['task']=='edit':
                r=row['example']
                assert row[v]['exact']==(row[v]['valid'] and r['expected']==d.get('text') and r['target'][0]==d['action'])
        print(v,len(results),Counter(row['example']['task'] for row in records))
