from readout import *
def panel(tag,groups,view,arms='RSMF',parts=1):
 data,outputs=collect(groups,list(arms))
 keys=[i for i,r in data.items() if r['view']==view]
 assert len(keys)=={'authored':273,'long':32,'real':59,'old':72}[view]
 assert all(set(keys)<=rows.keys() for rows in outputs.values())
 random.Random(782+len(keys)).shuffle(keys)
 for voter in range(2):
  for part in range(parts):
   name=f'{tag}{part}{voter}'
   rng=random.Random('oracle281'+name)
   seq=keys[part::parts]
   rng.shuffle(seq)
   mapping={};blind=[]
   for j,key in enumerate(seq,1):
    r=data[key];ident='q'+str(j)
    opts=collections.defaultdict(list)
    for a,items in outputs.items():opts[items[key]['text']].append(a)
    variants=list(opts.items())
    rng.shuffle(variants)
    entry=dict(case=ident,input=r['raw'],vocab=r['vocab'])
    if view=='long':
     entry.update(facts=r['facts'],difference=r['delta'],variant={'a':'А','b':'Б'}[r['variant']])
    entry['options']={chr(65+h):t for h,(t,vs) in enumerate(variants)}
    blind.append(entry)
    mapping[ident]=[key,[vs for t,vs in variants]]
   if (P/(name+'.private')).exists():
    assert load(P/(name+'.private'))==blind and thaw(P/(name+'.key.gz'))==mapping
   else:
    lines(P/(name+'.private'),blind)
    freeze(P/(name+'.key.gz'),mapping)
   print(name,len(seq),sum(len(o['options']) for o in blind))
if __name__=='__main__':
 if 'real' in sys.argv:panel('real',['real'],'real')
 if 'long' in sys.argv:panel('long',['mixed'],'long')
 if 'old' in sys.argv:panel('old',['mixed'],'old','RF')
 if 'fresh' in sys.argv:panel('fresh',['fresh1','fresh2'],'authored','RSMF',3)
