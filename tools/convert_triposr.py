#!/usr/bin/env python3
"""Convertit TripoSR (MIT, Stability AI / Tripo AI) en deux modèles Core ML utilisés par Bricolo.

Prérequis (Python 3.11) :
    pip install torch==2.7.0 torchvision==0.22.0 coremltools omegaconf einops transformers==4.38.2 \
                trimesh scikit-image scipy imageio "numpy<2" huggingface_hub pillow
    git clone https://github.com/VAST-AI-Research/TripoSR.git

Usage :
    python tools/convert_triposr.py /chemin/TripoSR sortie/
Produit TripoEncoder.mlpackage (image -> plans de caractéristiques) et TripoDecoder.mlpackage
(plans + points -> densité et couleur), à placer dans ~/Library/Application Support/Bricolo/Models/.
"""
import sys, types, torch, numpy as np, coremltools as ct

repo, out = sys.argv[1], sys.argv[2]
sys.path.insert(0, repo)
for name in ("torchmcubes", "rembg"):           # inutiles pour la conversion
    mod = types.ModuleType(name); mod.marching_cubes = None; sys.modules[name] = mod

import torch.nn as nn
import transformers.models.vit.modeling_vit as mv
from einops import rearrange
from tsr.system import TSR

# Core ML ne gère pas l'interpolation bicubique : positions DINO précalculées pour 512 x 512.
_cache = {}
def _interp(self, embeddings, height, width):
    if _cache: return _cache["x"]
    cls, pat = self.position_embeddings[:, :1], self.position_embeddings[:, 1:]
    n = int(pat.shape[1] ** 0.5); d = pat.shape[-1]
    pat = pat.reshape(1, n, n, d).permute(0, 3, 1, 2)
    pat = nn.functional.interpolate(pat, size=(height // self.config.patch_size, width // self.config.patch_size), mode="bicubic", align_corners=False)
    r = torch.cat([cls, pat.permute(0, 2, 3, 1).reshape(1, -1, d)], dim=1).detach().clone()
    _cache["x"] = r; return r
mv.ViTEmbeddings.interpolate_pos_encoding = _interp

m = TSR.from_pretrained("stabilityai/TripoSR", config_name="config.yaml", weight_name="model.ckpt").eval()

class Enc(nn.Module):
    def __init__(s, m): super().__init__(); s.m = m
    def forward(s, img):                              # 1,512,512,3 valeurs 0..1
        m = s.m
        t = m.image_tokenizer(rearrange(img[:, None], "B Nv H W C -> B Nv C H W", Nv=1))
        t = rearrange(t, "B Nv C Nt -> B (Nv Nt) C", Nv=1)
        tok = m.backbone(m.tokenizer(1), encoder_hidden_states=t)
        return m.post_processor(m.tokenizer.detokenize(tok))[0]      # 3,40,64,64

class Dec(nn.Module):
    def __init__(s, m): super().__init__(); s.m = m
    def forward(s, tri, pos):                         # pos : N,3 dans (-1, 1)
        idx = torch.stack((pos[..., [0, 1]], pos[..., [0, 2]], pos[..., [1, 2]]), dim=0)
        o = nn.functional.grid_sample(tri, idx[:, None], align_corners=False, mode="bilinear")[:, :, 0, :]
        o = s.m.decoder(o.permute(2, 0, 1).reshape(pos.shape[0], 120))
        return o["density"], o["features"]            # densité brute (avant exp) ; couleur = sigmoid(features)

img = torch.rand(1, 512, 512, 3)
with torch.no_grad():
    Enc(m)(img)                                       # remplit le cache de positions
    enc = torch.jit.trace(Enc(m), img, check_trace=False)
    tri = Enc(m)(img); pos = torch.rand(32768, 3) * 2 - 1
    dec = torch.jit.trace(Dec(m), (tri, pos), check_trace=False)
common = dict(minimum_deployment_target=ct.target.macOS14, convert_to="mlprogram")
ct.convert(dec, inputs=[ct.TensorType(name="triplane", shape=(3, 40, 64, 64)), ct.TensorType(name="points", shape=(32768, 3))],
           outputs=[ct.TensorType(name="density"), ct.TensorType(name="features")],
           compute_precision=ct.precision.FLOAT32, **common).save(f"{out}/TripoDecoder.mlpackage")
ct.convert(enc, inputs=[ct.TensorType(name="image", shape=(1, 512, 512, 3))], outputs=[ct.TensorType(name="triplane")],
           compute_precision=ct.precision.FLOAT16, **common).save(f"{out}/TripoEncoder.mlpackage")
print("ok")
