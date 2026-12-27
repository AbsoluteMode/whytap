from risks import *
def split():
    rs=load(D/'all.jsonl')
    flags=[r for r in rs if r['task']=='smart' and inspect(r)]
    print('smart risk',len(flags))
    edits=[r for r in rs if r['task']=='edit' and r.get('scene')!=None and inspect(r)]
    rng=random.Random(741813);rng.shuffle(flags)
    flags+=rng.sample(edits,min(90,len(edits)))
    for i in range(4):
        save(P/f'qa{i}.jsonl',[dict(id=r['id'],case=task_data(r)) for r in flags[i::4]])
    print('all risk',len(flags))
if __name__=='__main__':split()
