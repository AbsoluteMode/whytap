"""Offline verification of the Whytap Astra corpus. Python 3.10+ with Swift."""
from pathlib import Path
import sys,json,subprocess,tempfile,gzip,itertools
here=Path(__file__).resolve().parent
sys.path.insert(0,str(here/'tools'))
from session import apply
from pipeline import *
from history import phrases,texts,shingles
def test(exe):
 summaries=read(here/'audit/summary.json')
 ids=set();prompts=set();families=defaultdict(set);normalized=defaultdict(set);chunks=defaultdict(set)
 for task in ['smart','edit']:
  for split in ['train','test']:
   d=here/'data'/task
   rs=list(rows(d/(split+'.jsonl')))
   assert len(rs)==summaries[task][split]['n']
   with gzip.open(d/(split+'.messages.jsonl.gz'),'rt',encoding='utf-8') as handle:
    msg=[json.loads(line) for line in handle]
   tok=json.loads(gzip.decompress((d/(split+'.tokens.json.gz')).read_bytes()))
   lengths=rows(d/(split+'.lengths.jsonl'))
   original=swift(rs,False,exe)
   scored=swift([dict(r,answer=reply(r)) for r in rs],True,exe)
   grouped=defaultdict(list)
   for r,m,(ti,p,y),l,o,z in zip(rs,msg,tok,lengths,original,scored,strict=True):
    idx=r['id'];assert idx not in ids and r['task']==task and r['lang']=='ru'
    ids.add(idx)
    assert idx==m['id']==l['id'] and ti==task+'-'+idx
    assert m['split']==split==r['split']
    assert o['messages']==m['messages'] and m['target']==reply(r)
    assert p[-4:]==[248068,271,248069,271] and y[-1]==248046 and len(p)+len(y)<=4096
    assert 248044 not in p+y and 248046 not in y[:-1]
    assert len(p)==l['prompt'] and len(y)==l['completion']
    sig=key(dump(m['messages']));assert sig not in prompts,idx
    prompts.add(sig)
    if task=='smart':
     assert z.get('text')==outcome(r) and z['action']==('pass' if r['target']==PASS else 'clean')
     assert r['target']!=r['raw'] and r['view'] in ('authored','clean_replay')
     family=r['family'];grouped[family].append(r)
     used=[r['raw'],outcome(r)]
    else:
     assert r['live'] and r['mode']=='smart' and r['target'][0]==z['action']
     assert r['expected']==z['text']==apply(r['previous'],r['speech'],r['target'])
     family=r['session'];grouped[family].append(r)
     used=[r['previous']+' '+r['speech'],r['expected'],r['previous']]
    families[split].add(family)
    for s in used:
     normalized[split].add(norm(s));chunks[split].update(shingles(s))
   for name,g in grouped.items():
    if task=='smart':
     originals=[x for x in g if x['view']=='authored']
     assert 1<=len(originals)<=2 and len({x['target'] for x in originals})==len(originals)
     for x in g:
      if x['view']=='clean_replay':
       assert x['target']==PASS and any(x['source_id']==m['id'] and x['raw']==m['target'] and x['vocab']==m['vocab'] for m in originals)
    else:
     prev=g[0]['previous'];command=None
     for j,r in enumerate(g,1):
      assert r['step']==j and r['previous']==prev and r['precedingCommand']==command
      prev=r['expected']
      if r['target'][0]!='wait':command=r['speech']
      else:assert j<len(g) and g[j]['speech'].startswith(r['speech'])
   print(task,split,len(rs),'rows',len(grouped),'groups',flush=True)
   if task=='smart':
    originals={x['id']:x for x in rs if x['view']=='authored'}
    for z in rows(here/'diagnostics'/(split+'.plain.jsonl')):
     src=originals[z['source_id']]
     assert z['split']==split and z['id'] not in ids and norm(src['raw'])==norm(z['raw'])
     assert src['raw']!=z['raw'] and z['target']==src['target'] and z['vocab']==src['vocab']
 for d in (families,normalized,chunks):assert not d['test']&d['train']
 assert len(ids)==summaries['n']
 print('All IDs, Swift prompts, targets, replay states, token sizes and split boundaries verified.',len(ids))
if __name__=='__main__':
 for f,h in read(here/'manifest.json').items():assert sha(here/f)==h,f
 with tempfile.TemporaryDirectory() as t:
  exe=Path(t)/'replay'
  subprocess.run(['swiftc','-parse-as-library',*sorted((here/'protocol').glob('*.swift')),'-o',str(exe)],check=True)
  test(exe)
