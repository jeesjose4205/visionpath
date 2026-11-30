from ai_edge_litert.interpreter import Interpreter
from PIL import Image
from pathlib import Path
import numpy as np,time
m=Interpreter(model_path='assets/ml/deeplab_ade20k32.tflite',num_threads=4);m.allocate_tensors();i=m.get_input_details()[0];o=m.get_output_details()[0]
print('input',i['shape'],i['dtype'],'output',o['shape'],o['dtype'])
for name in ['bus','demo10','demo15','demo16']:
 p=Path('tools/depth_evaluation')/(name+'.jpg');im=Image.open(p).convert('RGB').resize((512,512),Image.Resampling.BILINEAR);x=(np.asarray(im,dtype=np.int16)-128).astype(np.int8)[None];m.set_tensor(i['index'],x);t=time.perf_counter();m.invoke();pred=m.get_tensor(o['index'])[0];ms=(time.perf_counter()-t)*1000
 if not np.isfinite(pred).all() or not ((pred>=0)&(pred<=31)&(pred==np.floor(pred))).all():raise ValueError('bad output')
 ids,counts=np.unique(pred.astype(np.uint8),return_counts=True);print(name,round(ms,1),'ms',dict(sorted(zip(ids.tolist(),counts.tolist()),key=lambda x:-x[1])[:8]))
 colors=np.zeros((512,512,3),dtype=np.uint8)
 for k,v in {1:(180,90,90),2:(140,140,140),4:(255,180,0),6:(200,150,255),7:(90,90,90),12:(0,200,200),13:(255,0,0),14:(180,130,70),15:(0,255,0),16:(0,0,255),20:(255,0,255),21:(255,255,0)}.items():colors[pred==k]=v
 overlay=(.58*np.asarray(im)+.42*colors).astype(np.uint8);Image.fromarray(overlay).save(p.with_name(name+'_semantic_overlay.png'))
