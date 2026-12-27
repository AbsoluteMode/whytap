"""Last attention block only, two QLoRA smoke steps. No model or adapter weights saved."""
import os
os.environ['HF_HUB_OFFLINE']='1'
from pack_data import *
from mlx_lm import load
from mlx_lm.tuner.utils import linear_to_lora_layers

import mlx.core as mx,mlx.nn as nn,mlx.optimizers as optim
from mlx.utils import tree_flatten
import time,math
mx.random.seed(42)
mx.set_cache_limit(128*1024**2)
mx.set_memory_limit(5200*1024**2)
model,tok=load("mac4")
model.freeze()
linear_to_lora_layers(model,1,dict(rank=16,scale=2.,dropout=0.0,keys=['self_attn.'+v+'_proj' for v in 'qkvo']))
model.eval()  # Keep the frozen prefix on its inference path. Dropout is zero.
p=tree_flatten(model.trainable_parameters())
assert len(p)==8 and sum(x.size for _,x in p)==393216 and all('layers.31.' in k for k,_ in p)

opt=optim.AdamW(learning_rate=1.e-5)
def loss(m,x,y):
    # Project only the answer positions. Avoid a 3300 x vocabulary logits tensor.
    h=m.language_model.model(x)
    scores=m.language_model.model.embed_tokens.as_linear(h[:,-y.shape[1]:])
    return nn.losses.cross_entropy(scores,y,reduction='mean')
f=nn.value_and_grad(model,loss)
data=read('train.jsonl')
rows=[]
for task in ('edit','smart'):
    case=next(z for z in data if z['task']==task and z.get('mode','smart')=='smart' and z['lang']=='ru' and z['kind']!='correct' and z['target']!=P)
    c=pack(case,'probe','train')
    p=tok.apply_chat_template(c['messages'],add_generation_prompt=True,enable_thinking=False,tokenize=True,return_dict=False)
    y=tok.encode(c['target'],add_special_tokens=False)+[248046]
    x=mx.array([p+y[:-1]])
    y=mx.array([y])
    start=time.perf_counter()
    v,g=f(model,x,y)
    opt.update(model,g)
    mx.eval(v,model.trainable_parameters(),opt.state)
    elapsed=time.perf_counter()-start
    norm=float(mx.sqrt(sum(mx.sum(x**2) for _,x in tree_flatten(g))))
    print(task,elapsed,round(mx.get_peak_memory()/1e9,3),float(v),norm,flush=True)
    assert math.isfinite(norm) and norm>0 and math.isfinite(float(v))
    rows.append(dict(task=task,sec=elapsed,peak_gb=mx.get_peak_memory()/1e9,loss=float(v),grad=norm,tokens=x.shape[1]))
Path('last-layer.json').write_text(json.dumps(rows,indent=2))
