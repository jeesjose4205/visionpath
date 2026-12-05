"""Evaluate the shipped classifier on Fashionpedia validation boxes and catalogue photos.
Pass the directory containing the official validation zip, annotation JSON and optional
previous product webps. Box-guided framing is an offline proxy for aiming a camera.
"""
import argparse
import io
import json
import statistics
import time
import zipfile
from pathlib import Path

import numpy as np
import tensorflow as tf
from PIL import Image

parser = argparse.ArgumentParser()
parser.add_argument("data", type=Path)
parser.add_argument("--detector",type=Path)
args = parser.parse_args()
assets = Path(__file__).resolve().parents[2] / "android/app/src/main/assets"
model = tf.lite.Interpreter(model_path=str(assets / "clothing_type.tflite"), num_threads=2)
model.allocate_tensors()
inputs, outputs = model.get_input_details()[0], model.get_output_details()[0]
labels = ["blazer","blouse","cardigan","dress","hoodie","jacket","jeans","nightgown","outerwear","pajamas","rain jacket","rain trousers","robe","shirt","shorts","skirt","sweater","T-shirt","tank top","tights","top","training top","trousers","tunic","vest","winter jacket","winter trousers"]
groups = {0:{"shirt","blouse"},1:{"top","T-shirt","training top"},4:{"jacket","winter jacket","rain jacket"},6:{"trousers","jeans"},8:{"skirt"},10:{"dress"}}
data = json.loads((args.data/"instances_attributes_val2020.json").read_text())
names = {im["id"]:im["file_name"] for im in data["images"]}
results = {}
if args.detector:
    locator=tf.lite.Interpreter(model_path=str(args.detector),num_threads=2)
    locator.allocate_tensors()
def resize(image,dx,dy,rw,rh,side):
    w,h=image.size
    # Match the app's half-pixel bilinear sampler, including uint8 rounding.
    a=np.asarray(image,dtype=np.float32)
    xx=np.clip(dx+(np.arange(side)+.5)*rw/side-.5,0,w-1)
    yy=np.clip(dy+(np.arange(side)+.5)*rh/side-.5,0,h-1)
    ix,iy=xx.astype(int),yy.astype(int)
    fx,fy=(xx-ix)[None,:,None],(yy-iy)[:,None,None]
    top=a[iy[:,None],ix]*(1-fx)+a[iy[:,None],np.minimum(ix+1,w-1)]*fx
    bot=a[np.minimum(iy+1,h-1)[:,None],ix]*(1-fx)+a[np.minimum(iy+1,h-1)[:,None],np.minimum(ix+1,w-1)]*fx
    return np.floor(top*(1-fy)+bot*fy+.5).astype("uint8")
def detect(image):
    image=resize(image,0,0,*image.size,320).astype(np.float32)/255
    image=(image-np.array([.485,.456,.406],dtype=np.float32))/np.array([.229,.224,.225],dtype=np.float32)
    locator.set_tensor(locator.get_input_details()[0]["index"],image[None])
    locator.invoke()
    logits,boxes=[locator.get_tensor(out["index"])[0] for out in locator.get_output_details()]
    scores=np.exp(logits-logits.max(axis=1,keepdims=True))
    scores/=scores.sum(axis=1,keepdims=True)
    candidates=[]
    for row,(x,y,w,h) in zip(scores,boxes):
        cls=row.argmax()
        if cls not in [0,1,2,3,4,5,6,7,8,9,10] or row[cls]<.80: continue
        if abs(x-.5)>w*.5 or abs(y-.5)>h*.5 or w*h<.10:continue
        candidates.append((float(row[cls])*float(w*h),int(cls),float(row[cls]),(float(x-w/2),float(y-h/2),float(x+w/2),float(y+h/2))))
    return max(candidates) if candidates else None
def measure(image, expected, group):
    if args.detector:
        start=time.perf_counter()
        detection=detect(image)
        category=None if detection is None else detection[1]
        outcome="withheld" if category is None else "correct" if expected & groups.get(category,set()) else "wrong"
        detector_ms=1000*(time.perf_counter()-start)
        results.setdefault((group,"localized broad category"),[]).append((outcome,detector_ms))
    pair={}
    regions=[1,.8]+(["box"] if args.detector and detection is not None else [])
    for fraction in regions:
        w,h = image.size
        if fraction=="box":
            l,t,r,b=detection[3]
            px,py=.08*(r-l),.08*(b-t)
            dx,dy=max(0,l-px)*w,max(0,t-py)*h
            rw,rh=min(w,(r+px)*w)-dx,min(h,(b+py)*h)-dy
        else:
            dx,dy=(1-fraction)*w/2,(1-fraction)*h/2
            rw,rh=w-2*dx,h-2*dy
        start = time.perf_counter()
        framed = resize(image,dx,dy,rw,rh,224)
        model.set_tensor(inputs["index"], np.asarray(framed,dtype="float32")[None]/127.5-1)
        model.invoke()
        ms = 1000*(time.perf_counter()-start)
        logits = model.get_tensor(outputs["index"])[0]
        score = 1/np.exp(logits-logits.max()).sum()
        result = "withheld" if score<.55 else "correct" if labels[logits.argmax()] in expected else "wrong"
        pair[fraction]=(result,ms)
        results.setdefault((group,fraction), []).append((result,ms))
    selected=pair[.8] if pair[.8][0]!="withheld" else (pair[1][0],pair[1][1]+pair[.8][1])
    results.setdefault((group,"crop then full on uncertainty"),[]).append(selected)
    if args.detector:
        # Preserve confirmed Wargon predictions. Only consult the localizer on
        # a withheld crop. A coarse label never resolves an ambiguous subtype.
        decision,elapsed=pair[.8]
        if decision=="withheld":
            elapsed+=detector_ms
            if detection is not None and detection[2]>=.96:
                decision="correct" if expected & groups.get(category,set()) else "wrong"
            elif detection is not None and pair["box"][0]!="withheld":
                decision=pair["box"][0]
                elapsed+=pair["box"][1]
            else:
                decision=pair[1][0]
                elapsed+=pair[1][1]+(pair["box"][1] if "box" in pair else 0)
        results.setdefault((group,"hybrid"),[]).append((decision,elapsed))
seen=set()
counts=dict.fromkeys(groups,0)
with zipfile.ZipFile(args.data/"val_test2020.zip") as archive:
    files={Path(n).name:n for n in archive.namelist() if n.endswith(".jpg")}
    for a in sorted(data["annotations"],key=lambda item:item["id"]):
        c=a["category_id"]
        if c not in groups or counts[c]>=10 or a["image_id"] in seen: continue
        x,y,w,h=a["bbox"]
        if min(w,h)<60 or names[a["image_id"]] not in files: continue
        image=Image.open(io.BytesIO(archive.read(files[names[a["image_id"]]]))).convert("RGB")
        box=(max(0,x-.20*w),max(0,y-.20*h),min(image.width,x+1.20*w),min(image.height,y+1.20*h))
        measure(image.crop(box), groups[c], "Fashionpedia" if counts[c]<5 else "Fashionpedia holdout")
        seen.add(a["image_id"])
        counts[c]+=1
for f in sorted(args.data.glob("*.webp")):
    if f.stem=="shirt" or f.stem.startswith("product-"):
        expected="shirt" if f.stem in {"shirt","product-85","product-86","product-87"} else "T-shirt" if f.stem=="product-84" else "dress"
        measure(Image.open(f).convert("RGB"),{expected},"catalogue")
for group, observations in results.items():
    times=[o[1] for o in observations]
    print(group, {r:sum(o[0]==r for o in observations) for r in ["correct","wrong","withheld"]},
          "first/mean/p95 ms", round(times[0]),round(statistics.mean(times)),round(np.percentile(times,95)), flush=True)
print("Target groups", counts)
