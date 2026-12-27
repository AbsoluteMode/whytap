"""Evaluate the two synthetic held-out sets on a local Basalt instance."""
import argparse, json, time, urllib.request, pathlib, statistics
import smart,edit
def run(port, task, adapter, destination, short=False):
    module={"edit":edit,"smart":smart}[task]
    cases=[c for c in module.cases() if c['split']=='test']
    result=[]
    path=pathlib.Path(destination)
    client=urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with path.open('x') as out:
        for i,c in enumerate(cases):
            d=dict(model="Qwen4-35B-A3B",messages=module.short_messages(c) if short else c['messages'],temperature=0,stream=False,max_tokens=160)
            if adapter: d["lora"]=adapter
            req=urllib.request.Request('http://127.0.0.1:%s/v1/chat/completions'%port,json.dumps(d,ensure_ascii=False).encode(),{'Content-Type':'application/json'})
            t=time.perf_counter()
            with client.open(req,timeout=60) as resp:
                response=json.load(resp)
                generation=resp.headers.get("X-LoRA-Generation")
            elapsed=round((time.perf_counter()-t)*1000)
            if adapter and (generation is None or int(generation)<1): raise RuntimeError("Adapter not active")
            item=response['choices'][0]
            text=item['message']['content'] or ''
            r=dict(id=c['id'],kind=c['kind'],answer=text,passed=bool(module.score(c,text)),ms=elapsed,generation=generation,finish=item['finish_reason'])
            result.append(r)
            print(json.dumps(r,ensure_ascii=False),file=out,flush=True)
            print(r['id'],r['passed'],elapsed,flush=True)
            time.sleep(.25)
    print(task, 'exact', sum(r['passed'] for r in result),'/',len(result), 'median ms',statistics.median(r['ms'] for r in result))
if __name__=="__main__":
    p=argparse.ArgumentParser()
    p.add_argument('--port',type=int,default=18284)
    p.add_argument('--adapters',action='store_true')
    p.add_argument('--short',action='store_true')
    p.add_argument('--prefix',default='baseline')
    p.add_argument('--task',choices=['edit','smart','both'],default='both')
    a=p.parse_args()
    for name in ['smart','edit'] if a.task=='both' else [a.task]:
        run(a.port,name,name if a.adapters else None,a.prefix+'-'+name+'.jsonl',a.short)
