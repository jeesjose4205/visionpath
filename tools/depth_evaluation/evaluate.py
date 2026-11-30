"""Run the bundled MiDaS model using the Android sample's central crop.
Usage: python tools/depth_evaluation/evaluate.py image.jpg [image ...]
Writes depth maps beside the input images; lighter means higher inverse depth.
"""
import sys, time
from pathlib import Path
import numpy as np
from PIL import Image
from ai_edge_litert.interpreter import Interpreter

model = Interpreter(model_path='assets/ml/midas_v21_small.tflite', num_threads=4)
model.allocate_tensors()
print('input:', model.get_input_details()[0]['shape'], model.get_input_details()[0]['dtype'])
print('output:', model.get_output_details()[0]['shape'], model.get_output_details()[0]['dtype'])
for name in sys.argv[1:]:
    image = Image.open(name).convert('RGB')
    side = min(image.size); left = (image.width-side)//2; top = (image.height-side)//2
    image = image.crop((left,top,left+side,top+side)).resize((256,256), Image.Resampling.NEAREST)
    arr = (np.asarray(image,dtype=np.float32)-115)/58
    model.set_tensor(model.get_input_details()[0]['index'], arr[None])
    start=time.perf_counter(); model.invoke(); elapsed=(time.perf_counter()-start)*1000
    result=model.get_tensor(model.get_output_details()[0]['index'])[0,:,:,0]
    finite=np.isfinite(result); low=result[finite].min(); high=result[finite].max()
    if not finite.all() or high <= low: raise ValueError(f'invalid output: {name}')
    output=((result-low)*255/(high-low)).astype(np.uint8)
    path=Path(name); Image.fromarray(output).save(path.with_name(path.stem+'_depth.png'))
    print(f'{name}: crop=({left},{top},{side}), inference_ms={elapsed:.1f}, range=({low:.2f},{high:.2f})')
    if path.name == 'bus.jpg':
        # Manually chosen patches, in original image coordinates, away from boundaries.
        for label,rect in {'foreground_person':(100,440,190,600), 'bus_body':(470,410,620,580), 'background_wall':(390,140,510,210)}.items():
            x0,y0,x1,y1=rect
            x0=int((x0-left)*256/side); x1=int((x1-left)*256/side)
            y0=int((y0-top)*256/side); y1=int((y1-top)*256/side)
            patch=result[max(0,y0):min(256,y1),max(0,x0):min(256,x1)]
            print(f'  {label}: n={patch.size}, median={np.median(patch):.2f}')
