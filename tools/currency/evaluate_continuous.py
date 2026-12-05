"""Host photo benchmark. Pass the Indian-Currency-DataSet zip from Himanshu507.
Two observations of each validation photo measure model throughput, not camera latency.
"""
import argparse
import io
import json
import time
import zipfile
from pathlib import Path
import numpy as np
from PIL import Image
import tensorflow as tf

args = argparse.ArgumentParser()
args.add_argument("archive")
args.add_argument("--observations", type=Path)
options = args.parse_args()
archive = zipfile.ZipFile(options.archive)
observations = []
model = tf.lite.Interpreter(model_path=str(Path(__file__).resolve().parents[2] / "assets/ml/currency_notes_yolo.tflite"), num_threads=2)
model.allocate_tensors()
inp, out = model.get_input_details()[0]["index"], model.get_output_details()[0]["index"]
photos = {Path(p).stem:p for p in archive.namelist() if "/images/val/" in p and not p.endswith("/")}
values = [100,10,200,20,500,50,5]
chosen = {2:[],3:[],5:[]}
for path in archive.namelist():
    if "/labels/val/" not in path or not path.endswith(".txt"): continue
    rows = archive.read(path).decode().strip().splitlines()
    if len(rows) != 1: continue
    cls = int(rows[0].split()[0])
    name = Path(path).stem
    if cls in chosen and len(chosen[cls]) < 10 and name in photos:
        chosen[cls].append(photos[name])

def predict(image):
    h,w = image.shape[:2]
    scale = min(640/w,640/h)
    nw,nh = int(w*scale+.5), int(h*scale+.5)
    xx,yy = np.clip((np.arange(nw)+.5)/scale-.5,0,w-1),np.clip((np.arange(nh)+.5)/scale-.5,0,h-1)
    x,y = xx.astype(int),yy.astype(int)
    fx,fy = (xx-x)[None,:,None],(yy-y)[:,None,None]
    a = image[y[:,None],x]*(1-fx)+image[y[:,None],np.minimum(x+1,w-1)]*fx
    b = image[np.minimum(y+1,h-1)[:,None],x]*(1-fx)+image[np.minimum(y+1,h-1)[:,None],np.minimum(x+1,w-1)]*fx
    canvas = np.full((1,640,640,3),114/255,np.float32)
    dx,dy=(640-nw)//2,(640-nh)//2
    canvas[0,dy:dy+nh,dx:dx+nw] = (a*(1-fy)+b*fy)/255
    model.set_tensor(inp,canvas)
    model.invoke()
    rows=model.get_tensor(out)[0]
    row=rows[np.argmax(rows[:,4])]
    if row[4] < .60 or row[2] <= row[0] or row[3] <= row[1]: return None
    rect = np.clip((row[:4]*640 - [dx,dy,dx,dy])/scale, 0, [w,h,w,h])
    return values[int(row[5])], rect

times=[]
confirmed=[]
for cls, paths in chosen.items():
    for path in paths:
        expected={2:50,3:100,5:500}[cls]
        image=np.asarray(Image.open(io.BytesIO(archive.read(path))).convert("RGB"))
        start=time.perf_counter()
        predictions=[]
        for index in range(2):
            found=predict(image)
            if found is None:
                h,w=image.shape[:2]
                side=round(.8*min(w,h))
                x,y=(w-side)//2,(h-side)//2
                found=predict(image[y:y+side,x:x+side])
                if found: found=(found[0],found[1]+[x,y,x,y])
            predictions.append(found[0] if found else None)
        ms=1000*(time.perf_counter()-start)
        correct=predictions==[expected,expected]
        print(Path(path).name, expected, predictions, round(ms),flush=True)
        if correct: confirmed.append(ms)
        times.append(ms)
        if options.observations:
            obs = {"image":Path(path).name, "expected":expected, "confirmed":correct}
            if correct:
                l,t,r,b=found[1]
                h,w=image.shape[:2]
                obs["box"]=[l/w,t/h,r/w,b/h]
                samples=[]
                for yy in range(6):
                    for xx in range(6):
                        col=int(np.clip(l+(r-l)*(.1+.8*(xx+.5)/6),0,w-1))
                        row=int(np.clip(t+(b-t)*(.1+.8*(yy+.5)/6),0,h-1))
                        red,green,blue=map(int,image[row,col])
                        samples.append([(red+2*green+blue)/4,(red-green)*.7,(blue-green)*.7])
                samples=np.array(samples)
                samples[:,0]-=samples[:,0].mean()
                obs["values"]=samples.flatten().tolist()
            observations.append(obs)
if options.observations: options.observations.write_text(json.dumps(observations))
print("Pairs",len(times),"correct",len(confirmed),"first/mean/p95 ms",round(times[0]),round(np.mean(times)),round(np.percentile(times,95)))
if confirmed: print("Correct pair mean/p95 ms",round(np.mean(confirmed)),round(np.percentile(confirmed,95)))
