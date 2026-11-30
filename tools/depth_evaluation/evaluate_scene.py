"""Host smoke test for Places365 LiteRT. Reports raw top-three labels; not a safety benchmark."""
from ai_edge_litert.interpreter import Interpreter
from PIL import Image
from pathlib import Path
import numpy as np,sys,time
model=Interpreter(model_path='assets/ml/places365_resnet18.tflite',num_threads=4)
model.allocate_tensors()
labels=[line.split()[0] for line in Path('assets/ml/places365_labels.txt').read_text().splitlines()]
print('input',model.get_input_details()[0]['shape'],'output',model.get_output_details()[0]['shape'])
for filename in sys.argv[1:]:
 im=Image.open(filename).convert('RGB'); side=min(im.size); x=(im.width-side)//2; y=(im.height-side)//2
 im=im.crop((x,y,x+side,y+side)).resize((224,224),Image.Resampling.NEAREST)
 image=np.asarray(im,dtype=np.float32)/255; image=(image-[.485,.456,.406])/[.229,.224,.225]
 image=np.transpose(image.astype(np.float32),(2,0,1))[None]
 model.set_tensor(model.get_input_details()[0]['index'],image); start=time.perf_counter();model.invoke();ms=(time.perf_counter()-start)*1000
 logits=model.get_tensor(model.get_output_details()[0]['index'])[0];p=np.exp(logits-logits.max());p/=p.sum();best=p.argsort()[-3:][::-1]
 print(Path(filename).name,'ms',round(ms,1),'top3',[(labels[i],round(float(p[i]),3)) for i in best])
