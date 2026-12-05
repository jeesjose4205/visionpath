"""Convert the YOLOS checkpoint to arrays for the static LiteRT exporter."""
import sys
from pathlib import Path
import numpy as np
import torch
import torch.nn.functional as F
import hashlib

source,target=map(Path,sys.argv[1:3])
with source.open("rb") as checkpoint:
    digest = hashlib.file_digest(checkpoint, "sha256").hexdigest()
if digest != "1b5f4cc272f8f32b2f25b129f9ce7df4756cb030d5fbd234c790b6a9eef962a1":
    raise ValueError("Unexpected Fashionpedia checkpoint")
state=torch.load(source,map_location="cpu",weights_only=True)
def resize(pos):
    batch=pos.shape[0]
    patch=pos[:,1:-100].reshape(batch,32,54,384).permute(0,3,1,2)
    patch=F.interpolate(patch,size=(20,20),mode="bicubic",align_corners=False)
    return torch.cat([pos[:,:1],patch.permute(0,2,3,1).reshape(batch,400,384),pos[:,-100:]],dim=1)
state["vit.embeddings.position_embeddings"]=resize(state["vit.embeddings.position_embeddings"])
state["vit.encoder.mid_position_embeddings"]=resize(state["vit.encoder.mid_position_embeddings"][:,0])[:,None]
np.savez(target,**{k:v.detach().numpy() for k,v in state.items()})
print("Source SHA256",digest)
