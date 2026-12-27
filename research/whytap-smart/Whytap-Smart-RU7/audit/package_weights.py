from prepare import *
from adapter import convert
import math,shutil,numpy as np
from safetensors.numpy import load_file
dest=Path(os.environ['DIST'])
data=dict(base='Qwen/Qwen3.5-4B',revision='851bf6e806efd8d0a36b00ddf55e13ccb7b8cd0a',init=read('train.json')['base']['sha'],results={})
for arm,folder in [('R',FIVE/'download-A'),('C',P/'download-C'),('T',P/'download-T')]:
    record=read('train.json')['base'] if arm=='R' else read(P/(arm+'.records'))['64']
    root=folder/str(record['step'])
    assert record==read(root/'record.json')
    if arm!='R':assert record['order']==read('train.json')['order']
    steps=read(root/'smart-train.json')
    assert len(steps)==record['step']
    d=dest/arm
    d.mkdir(exist_ok=True)
    write(d/'steps.json',steps)
    src=root/'smart'
    assert record['sha']==sha(src/'adapter_model.safetensors')
    shutil.copytree(src,d/'peft',dirs_exist_ok=True)
    v=convert(src,d/'mlx')
    assert v['peftSHA256']==record['sha'] and v['steps']==len(steps)
    a=load_file(src/'adapter_model.safetensors')
    if arm=='R':base=a
    else:
        assert set(a)==set(base)
        v['changedFromR']=sum(not np.array_equal(a[k],b) for k,b in base.items())
        assert v['changedFromR']==64
    data['results'][arm]=dict(checkpoint=record,selected=v)
assert len({r['checkpoint']['sha'] for r in data['results'].values()})==3
assert [x['lr'] for x in read(dest/'C/steps.json')]==[x['lr'] for x in read(dest/'T/steps.json')]
write('training.json',data)
