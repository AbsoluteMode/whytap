"""Greedy A/B on one fixed MLX 4-bit base. Only the prefilled system prompt is reusable."""
import os
os.environ['HF_HUB_OFFLINE']='1'
os.environ['TOKENIZERS_PARALLELISM']='false'
from pack_data import *
import copy, time, gc, statistics, argparse
import mlx.core as mx
from mlx_lm import load,stream_generate
from mlx_lm.models.cache import make_prompt_cache

def bench(task,rows,folder,adapter,model_dir):
    model,tok=load(str(model_dir),adapter_path=str(adapter/task) if adapter else None)
    def prompt(messages):
        return tok.apply_chat_template(messages,tokenize=True,enable_thinking=False,add_generation_prompt=True,return_dict=False)
    groups=defaultdict(list)
    for r in rows:
        if r['split']=='test':groups[r['messages'][0]['content']].append(r)
    print(task, 'groups',list(map(len,groups.values())),flush=True)
    label='lora' if adapter else 'base'
    out=folder/f'{label}-{task}.jsonl'
    with out.open('x') as f:
        for idx,(system,batch) in enumerate(groups.items()):
            # Never include variable user text or any earlier case in the shared cache.
            prefix=prompt([dict(role='system',content=system),dict(role='user',content='probe')])
            until=next(i for i in range(1,len(prefix)) if prefix[i]==tok.convert_tokens_to_ids('<|im_start|>'))
            prefix=prefix[:until]
            cache=make_prompt_cache(model)
            t=time.perf_counter()
            for start in range(0,len(prefix),512):
                model(mx.array([prefix[start:start+512]]),cache=cache)
                mx.eval([c.state for c in cache])
            mx.synchronize()
            cold=time.perf_counter()-t
            print(task,idx,'prefix',len(prefix),'prefill_sec',round(cold,3),flush=True)
            for i,r in enumerate(batch):
                t=time.perf_counter()
                p=prompt(r['messages'])
                assert p[:until]==prefix and p[-4:]==[248068,271,248069,271]
                cur=copy.deepcopy(cache)
                chunks=[]
                first=None
                for a in stream_generate(model,tok,prompt=p[until:],prompt_cache=cur,max_tokens=256):
                    chunks.append(a.text)
                    if first is None and a.text:first=time.perf_counter()-t
                elapsed=time.perf_counter()-t
                rec=dict(id=r['id'],answer=''.join(chunks),truncated=a.finish_reason=='length',
                        tokens=a.generation_tokens,ms=round(elapsed*1000),first_ms=round((first or elapsed)*1000),
                        prefix_ms=round(cold*1000),peak_gb=round(a.peak_memory,3),prompt_len=len(p))
                print(json.dumps(rec,ensure_ascii=False),file=f,flush=True)
                if i%20==0:print(task,idx,i+1,'/',len(batch),rec['ms'],'ms',rec['peak_gb'],'GB',flush=True)
                del cur
            del cache
    del model,tok
    gc.collect()
    mx.clear_cache()
if __name__=='__main__':
    a=argparse.ArgumentParser()
    a.add_argument('--model',type=Path,default=Path('mac4'))
    a.add_argument('--adapter',type=Path)
    a.add_argument('--dest',type=Path,default=Path('mac_results'))
    a.add_argument('--tool',choices=['smart','edit'])
    a.add_argument('--public-only',action='store_true')
    args=a.parse_args()
    args.dest.mkdir(exist_ok=True,mode=0o700)
    data,_=datasets(not args.public_only and Path('real_private.jsonl').is_file(),train=False)
    for task in ([args.tool] if args.tool else ('smart','edit')):bench(task,data[task],args.dest,args.adapter,args.model)
