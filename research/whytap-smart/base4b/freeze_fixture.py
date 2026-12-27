"""Export actual request bytes for synthetic inputs, including the Swift JSON key order."""
from bench import *
def main():
    clean=[]; keys=set()
    for j in ('smart1','edit1'):
        rows,idx=loadgz(D/(j+'.key.gz'))
        packet={x['id']:x for x in loadgz(D/(j+'.in.gz'))}
        keyed={(i,v):packet[k]['messages'] for i,v,k in idx}
        for r in rows:
            if r['group'] not in ('structure','transfer','live','intent','clean','vocab'):continue
            i=r['idx']
            base=keyed[i,'base']
            assert i not in keys
            keys.add(i)
            for k in ('prompt','hint','both','tool'):
                assert make(r,base,k)==keyed[i,k],(i,k)
            clean.append(dict(row=r,messages=base))
    assert len(keys)==314
    Path('fixture/synthetic.jsonl').write_text(''.join(compact(x)+'\n' for x in clean))
    print(len(keys),'synthetic first-round requests and all variants confirmed')
if __name__=='__main__':main()
