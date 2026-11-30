"""Host diagnostic only; manual image labels are not ground truth safety labels."""
from pathlib import Path
from PIL import Image
from ai_edge_litert.interpreter import Interpreter
import numpy as np, json
root=Path('tools/environment_evaluation')
labels=[x.split()[0] for x in Path('assets/ml/places365_labels.txt').read_text().splitlines()]
scene=Interpreter(model_path='assets/ml/places365_resnet18.tflite',num_threads=4);scene.allocate_tensors()
seg=Interpreter(model_path='assets/ml/deeplab_ade20k32.tflite',num_threads=4);seg.allocate_tensors()
rows=[]
for meta in json.loads((root/'image_sources.json').read_text(encoding='utf8')):
 p=root/meta['file'];im=Image.open(p).convert('RGB');side=min(im.size);l=(im.width-side)//2;t=(im.height-side)//2
 crop=im.crop((l,t,l+side,t+side)).resize((224,224),Image.Resampling.NEAREST)
 x=np.asarray(crop,dtype=np.float32)/255;x=(x-[.485,.456,.406])/[.229,.224,.225];x=np.transpose(x.astype(np.float32),(2,0,1))[None]
 scene.set_tensor(scene.get_input_details()[0]['index'],x);scene.invoke();logits=scene.get_tensor(scene.get_output_details()[0]['index'])[0];probs=np.exp(logits-logits.max());probs/=probs.sum();idx=probs.argsort()[-3:][::-1]
 a=im.resize((512,512),Image.Resampling.BILINEAR);b=(np.asarray(a,dtype=np.int16)-128).astype(np.int8)[None];seg.set_tensor(seg.get_input_details()[0]['index'],b);seg.invoke();mask=seg.get_tensor(seg.get_output_details()[0]['index'])[0].astype(np.uint8)
 left=(mask[102:307,:170]==1).mean();right=(mask[102:307,342:][:,::-1]==1).mean();middle=(mask[102:307,170:340]==4).mean();lower=(np.isin(mask[256:,170:341],[4,7,10,12,14,29,30])).mean()
 possible=left>=.35 and right>=.35 and middle>=.08 and lower>=.3
 rows.append({'file':p.name,'candidate_group':meta['category'],'scene_top3':[(labels[i],round(float(probs[i]),4)) for i in idx], 'passage_pattern':bool(possible),'left_wall':round(float(left),3),'right_wall':round(float(right),3),'mid_floor':round(float(middle),3),'lower_surface':round(float(lower),3),'door_fraction':round(float((mask==15).mean()),3)})
(root/'results.json').write_text(json.dumps(rows,indent=2),encoding='utf8')
for r in rows:print(r['file'],r['scene_top3'][0], 'passage',r['passage_pattern'],'door',r['door_fraction'])
