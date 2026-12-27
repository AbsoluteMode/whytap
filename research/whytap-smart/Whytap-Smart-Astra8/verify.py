"""Offline structural checks for Whytap Smart Astra8. Run in the unpacked directory."""
import json,sys,hashlib,math,re
from pathlib import Path
root=Path(__file__).resolve().parent
def read(f):return json.loads((root/f).read_text())
def sha(f):return hashlib.sha256((root/f).read_bytes()).hexdigest()
def tensors(path):
 b=(root/path).read_bytes()
 n=int.from_bytes(b[:8],'little')
 header=json.loads(b[8:n+8])
 assert n+8<len(b)
 files={k:v for k,v in header.items() if k!='__metadata__'}
 assert len(files)==64
 assert all(len(t['shape'])==2 and 16 in t['shape'] for t in files.values())
 return files
def check():
 for f,h in read('manifest.json').items():
  assert sha(f)==h,f
 config=read('audit/design.json')
 train=read('audit/training.json')
 auto=read('audit/auto.json')
 prev=[]
 for a,n,step in [('S',512,64),('M',1536,192),('F',3047,381)]:
  record=train[a]['record']
  assert record['order']==config['order'] and record['step']==step
  assert sum(config['stats'][str(n)]['classes'].values())==n
  pf=f'{a}/peft/adapter_model.safetensors'
  mf=f'{a}/mlx/adapters.safetensors'
  assert sha(pf)==record['sha']==train[a]['stats']['peftSHA256']
  assert sha(mf)==train[a]['stats']['sha256']
  for f in [pf,mf]:tensors(f)
  p=read(f'{a}/peft/adapter_config.json')
  assert p['r']==16 and p['lora_alpha']==32 and p['base_model_name_or_path']=='Qwen/Qwen3.5-4B'
  s=read(f'{a}/steps.json')
  assert len(s)==step and s[:len(prev)]==prev
  assert all(v['step']==i+1 and math.isfinite(v['nll']) and v['grad_norm']>0 for i,v in enumerate(s))
  prev=s
 rows=[json.loads(l) for l in (root/'audit/synthetic.jsonl').read_text().splitlines()]
 assert len(rows)==len({o['id'] for o in rows})==726
 assert all(r['case']['view']!='real' and set(r['models'])==set('RSMF') for r in rows)
 authored=[r for r in rows if r['case']['view']=='authored']
 assert len(authored)==273 and len(set(r['case']['family'] for r in authored))==162
 scores=read('audit/fresh_scores.json')
 assert set(scores)=={r['id'] for r in authored}
 html=(root/'compare.html').read_text()
 cards=json.loads(re.search('<script id="rows" type="application/json">(.*?)</script>',html,re.S)[1])
 assert len(cards)==273
 by={r['id']:r for r in cards}
 for r in authored:
  z=by[r['case']['id']]
  assert z['raw']==r['case']['raw'] and z['vocab']==r['case']['vocab']
  for a in 'RSMF':
   assert z[a]['text']==r['models'][a]['text']
   assert z[a]['gr']==scores[r['id']][a]
 for a in 'RSMF':
  assert auto[a]['all']['n']==785
  assert auto[a]['authored']['exact']==sum(r['models'][a]['text']==(r['case']['raw'] if r['case']['target']=='<WHYTAP_PASS>' else r['case']['target']) for r in authored)
  if a in 'RF':
   assert sum(min(r[a])==4 for r in scores.values())==read('audit/fresh_summary.json')['all'][a]['ready']
   assert sum(min(r[a])<=1 for r in scores.values())==read('audit/fresh_summary.json')['all'][a]['risk']
 assert read('audit/real_summary.json')['all']['n']==59
 assert read('audit/long_summary.json')['all']['n']==32
 print('OK · 3 PEFT/MLX checkpoints, 726 synthetic inputs × 4 versions, 273 scored comparisons')
if __name__=='__main__':check()
