"""Run python3 -B verify.py inside the extracted Astra9 directory. No weights or network."""
from pathlib import Path
import sys,tempfile,subprocess,gzip,json
if not __debug__:raise RuntimeError('Run without -O')
here=Path(__file__).resolve().parent
sys.path.insert(0,str(here/'tools'))
from core import *

def check(exe,token_file=None):
 tokenizer=None
 if token_file:
  from tokenizers import Tokenizer
  assert sha(token_file)==TOKSHA
  tokenizer=Tokenizer.from_file(str(token_file))
 summary=read(here/'audit/summary.json')
 actual=set();all_fams={};seen_prompts=set()
 textowners={};gramowners={};ids_by_split=defaultdict(set)
 data=here/'data/smart'
 nr=0
 for split in ('train','dev','test'):
  rs=list(rows(data/(split+'.jsonl')))
  meta=summary['smart'][split]
  assert len(rs)==meta['n']==summary['tokens'][split]['n']
  with gzip.open(data/(split+'.messages.jsonl.gz'),'rt',encoding='utf-8') as handle:
   raw=[json.loads(line) for line in handle]
  lengths=rows(data/(split+'.lengths.jsonl'))
  tokens=json.load(gzip.open(data/(split+'.tokens.json.gz')))
  ins=swift(exe,rs);outs=swift(exe,[dict(r,answer=r['target']) for r in rs],True)
  fam=defaultdict(list);totalp=totala=0
  for r,m,l,(i,p,y),s,t in zip(rs,raw,lengths,tokens,ins,outs,strict=True):
   k=r['id'];g=r['family']
   assert r['split']==m['split']==split and r['task']=='smart' and r['lang']=='ru'
   assert r['origin']=='gpt-6.3-astra' and r['view']=='authored' and not r['replay']
   assert (r['domain']=='learn')==(split=='test')
   assert k not in actual and k==m['id']==l['id'] and i=='smart-'+k
   actual.add(k);ids_by_split[split].add(k);fam[g].append(r)
   assert (r['target']==PASS)==(r['kind']=='pass')
   assert r['target']!=r['raw'] and r['raw'] and outcome(r).strip()
   if r['kind']=='term':assert any(w in r['target'] and w not in r['raw'] for w in r['vocab'])
   assert m['target']==r['target'] and s['messages']==m['messages']
   assert t['text']==outcome(r) and t['action']==('pass' if r['target']==PASS else 'clean')
   prompt=render(m['messages'])
   assert key(prompt) not in seen_prompts
   seen_prompts.add(key(prompt))
   user=m['messages'][1]['content']
   if r['vocab']:
    prefix,user=user.split('\n\n',1)
    assert prefix.startswith('Vocab: ') and json.loads(prefix[len('Vocab: '):])==r['vocab'],k
   assert user=='Input language hint: ru\n\nTranscription mode: smart\n\n<transcript>\n'+r['raw']+'\n</transcript>',k
   assert not any(tag in r['raw'] for tag in ['<|im_start|>','<|im_end|>','<transcript>','</transcript>','<WHYTAP_']),k
   assert len(p)==l['prompt'] and len(y)==l['completion'] and p[-4:]==[248068,271,248069,271]
   assert 1<len(y)<=240 and len(p)+len(y)<=4096 and y[-1]==248046 and 248046 not in y[:-1] and 248044 not in p+y
   if tokenizer:
    assert tokenizer.encode(prompt,add_special_tokens=False).ids==p,k
    assert tokenizer.encode(r['target'],add_special_tokens=False).ids+[248046]==y,k
   totalp+=len(p);totala+=len(y)
   for v in [r['raw'],outcome(r)]:
    assert textowners.setdefault(norm(v),g)==g,(k,'normalized match')
    for gram in grams(v):
     assert gramowners.setdefault(gram,g)==g,(k,'8-word match')
  assert totalp==summary['tokens'][split]['prompt'] and totala==summary['tokens'][split]['completion']
  assert len(fam)==meta['families'] and sum(r['kind']=='pass' for r in rs)==meta['pass_count']
  for g,group in fam.items():
   assert g not in all_fams and len(group) in (1,2)
   all_fams[g]=group
   if len(group)==2:
    assert len(set(r['raw'] for r in group))==len(set(outcome(r) for r in group))==2
    assert group[0]['vocab']==group[1]['vocab']
    assert not any(a['target']==b['raw'] for a in group for b in group),g
    assert all(a['series']==group[0]['series'] for a in group)
  nr+=len(rs)
  print(split,len(rs),'examples',len(fam),'families',totala,'target tokens')
 assert len(actual)==nr==summary['total']['n']
 assert len(all_fams)==summary['total']['families']==summary['authored']-summary['excluded']
 src=read(here/'audit/source.json')
 assert summary['reviewed']==summary['authored']==sum(v['count'] for v in src.values() if v['reviewed'])
 assert len(src)==18 and all(v['reviewed'] for v in src.values())
 reviewed=list(rows(here/'audit/review.jsonl'))
 assert len(reviewed)==summary['review_issues']==sum(v['edits'] for v in src.values())
 assert all(i['why'].strip() and 0<i['n']<=src[i['file']]['count'] for i in reviewed)
 assert len({(i['file'],i['n']) for i in reviewed})==len(reviewed)
 assert {f'{k}-{i:03d}' for k,v in src.items() for i in range(1,v['count']+1)}==set(all_fams)|set(read(here/'audit/exclusions.json'))
 assert sum(len(g)==2 for g in all_fams.values())==summary['total']['pairs']
 assert all(len(g)==2 for g in all_fams.values() if g[0]['series']=='edge')
 assert set(read(here/'audit/exclusions.json')).isdisjoint(all_fams)
 assert set(read(data/'train.subsets.json'))=={'512','1536',str(len(ids_by_split['train']))}
 expected={s for s,rg in all_fams.items() if len(rg)==2}
 for row in rows(here/'audit/pairs.jsonl'):
  g=row['family'];expected.remove(g)
  group=sorted(all_fams[g],key=lambda x:x['id'])
  assert row['ids']==[r['id'] for r in group] and row['actions']==['pass' if r['target']==PASS else 'clean' for r in group]
 assert not expected
 broken=read(here/'audit/swift-regression.json')['cases']
 assert len(broken)==2 and all(x['input']['id'] not in actual for x in broken)
 rows_to_check=[dict(x['input'],answer=x['input']['target']) for x in broken]
 for c,t in zip(broken,swift(exe,rows_to_check,True),strict=True):
  assert outcome(c['input'])==c['expected'] and t==c['observed']
  assert 'cd ..' in c['expected'] and c['expected'].replace('cd ..','cd..')==t['text']
 print('Reproduced the two separate cd spacing failures outside the model dataset.')
 previous=[]
 sub=read(data/'train.subsets.json')
 for size in sorted(sub,key=int):
  ids=sub[size];used=set(ids)
  assert ids[:len(previous)]==previous
  assert int(size)==len(used)==len(ids) and used<=ids_by_split['train']
  assert all(len({r['id'] in used for r in group})==1 for group in all_fams.values())
  previous=ids
 assert set(previous)==ids_by_split['train']
 print('All entries passed Swift, integrity, family, token boundary and overlap checks.')
if __name__=='__main__':
 for f,h in read(here/'manifest.json').items():assert sha(here/f)==h,f
 for name in ('README.md','examples.md'):
  for loc in re.findall(r'\]\(([^)]+)\)',(here/name).read_text()):
   if not loc.startswith('https:'):assert (here/loc).exists(),loc
 with tempfile.TemporaryDirectory() as td:
  exe=Path(td)/'replay'
  subprocess.run(['swiftc',*map(str,sorted((here/'protocol').glob('*.swift'))),'-o',str(exe)],check=True)
  check(exe,sys.argv[1] if len(sys.argv)>1 else None)
