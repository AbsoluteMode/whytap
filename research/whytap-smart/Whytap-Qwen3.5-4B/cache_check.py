from mac_eval import *
def check(task,db,folder,label,adapter):
    source={r['id']:r for r in read(folder/f'{label}.evaluated')}
    groups={}
    for r in db[task]:
        if not r['id'].startswith('local-'):
            groups.setdefault(r['messages'][0]['content'],r)
    m,tok=load('mac4',adapter_path=str(adapter/task) if adapter else None)
    tests=[]
    for r in groups.values():
        t=time.perf_counter()
        p=tok.apply_chat_template(r['messages'],tokenize=True,enable_thinking=False,add_generation_prompt=True,return_dict=False)
        text=''.join(v.text for v in stream_generate(m,tok,prompt=p,max_tokens=256))
        elapsed=time.perf_counter()-t
        expected=source[r['id']]
        tests.append(dict(id=r['id'],ms=round(elapsed*1000),cached_ms=expected['ms'],same=text==expected['answer']))
    return tests
if __name__=='__main__':
    data,_=datasets(False,False)
    result=[]
    label=sys.argv[1]
    for task in ('smart','edit'):
        result.extend(check(task,data,Path('mac_results'),label,Path('mlx') if label=='lora' else None))
        mx.clear_cache()
    print(result)
    Path('mac_results/'+label+'.cache.json').write_text(json.dumps(result,indent=2))
