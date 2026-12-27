from readout import *
from adapter import convert
import shutil
dest=Path('../Whytap-Smart-Astra8')
dest.mkdir(exist_ok=True)
data={}
for a,k in steps.items():
 root=P/f'download-{a}'/str(k)
 if not (root/'smart/adapter_model.safetensors').exists():continue
 rec=ref(a)
 assert rec['arm']=='astrar8a' and rec['step']==k and rec['order']==read('design.json')['order']
 assert rec['sha']==sha(root/'smart/adapter_model.safetensors')
 out=dest/a
 out.mkdir(exist_ok=True)
 for name in ['adapter_model.safetensors','adapter_config.json']:
  (out/'peft').mkdir(exist_ok=True)
  shutil.copyfile(root/'smart'/name,out/'peft'/name)
 write(out/'steps.json',read(root/'smart-train.json'))
 if a!='S':
  prev='S' if a=='M' else 'M'
  assert read(out/'steps.json')[:steps[prev]]==read(dest/prev/'steps.json')
 info=convert(root/'smart',out/'mlx')
 assert info['peftSHA256']==rec['sha'] and info['steps']==k
 data[a]=dict(record=rec,stats=info)
write('training.json',data)
