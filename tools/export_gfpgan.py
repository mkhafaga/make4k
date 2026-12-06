"""Exports TencentARC's GFPGAN v1.4 (Apache-2.0) to ONNX for make4k_faces.exe.

Run once by a maintainer (needs PyTorch, onnx and onnxruntime; see the README).
The result is published as a release asset and fetched with a pinned SHA256 by
tools/fetch_engine.ps1, so normal builds never need PyTorch.

Usage: python export_gfpgan.py <GFPGANv1.4.pth> <out.onnx>

- The network code is fetched from GFPGAN at a pinned commit, hash-checked, and
  its two basicsr imports are replaced by local equivalents.
- The checkpoint is loaded with weights_only=True (no code in it can run).
- Noise is the network's fixed noise (randomize_noise=False): repeatable
  output, and every operation runs on DirectML.
- Weights are stored as float16 (half the size); the graph computes in float32.
- The export is checked against PyTorch on a test face before it is written.
"""
import hashlib
import sys
import tempfile
import types
import urllib.request
from pathlib import Path

import numpy as np
import torch
from torch import nn

COMMIT = "7552a7791caad982045a7bbe5634bbf1cd5c8679"
ARCH_FILES = {
    "stylegan2_clean_arch.py": "274f6a66c0c56ee565e0df9e77a90d2a475c766419e15026273ca10f0dfd0ba0",
    "gfpganv1_clean_arch.py": "576f44f3aae39e21a8138fe51f8ec96c0b94559e08fc10c78416e8658ac290a9",
}
CHECKPOINT_SHA256 = "e2cd4703ab14f4d01fd1383a8a8b266f9a5833dacee8e6a79d3bf21a1b6be5ad"  # GFPGANv1.4.pth, release v1.3.4
ARCH_URL = f"https://raw.githubusercontent.com/TencentARC/GFPGAN/{COMMIT}/gfpgan/archs/" + "{}"


def load_arch(tmp: Path):
    pkg = tmp / "gfparch"
    pkg.mkdir()
    (pkg / "__init__.py").write_text("")
    for name, sha in ARCH_FILES.items():
        src = urllib.request.urlopen(ARCH_URL.format(name), timeout=60).read()
        if hashlib.sha256(src).hexdigest() != sha:
            raise RuntimeError(f"{name}: SHA256 mismatch")
        text = src.decode("utf-8")
        text = text.replace("from basicsr.utils.registry import ARCH_REGISTRY\n", "from ._shim import ARCH_REGISTRY\n")
        text = text.replace("from basicsr.archs.arch_util import default_init_weights\n", "from ._shim import default_init_weights\n")
        if "basicsr" in text:
            raise RuntimeError(f"unexpected basicsr import left in {name}")
        (pkg / name).write_text(text, encoding="utf-8")
    (pkg / "_shim.py").write_text(
        "class _Registry:\n"
        "    def register(self, *a, **k):\n"
        "        return (lambda obj: obj) if not a or not callable(a[0]) else a[0]\n"
        "ARCH_REGISTRY = _Registry()\n"
        "def default_init_weights(*a, **k):\n"
        "    pass  # weights are loaded from the checkpoint\n"
    )
    sys.path.insert(0, str(tmp))
    from gfparch.gfpganv1_clean_arch import GFPGANv1Clean  # noqa: E402

    return GFPGANv1Clean


class Restorer(nn.Module):
    """Takes RGB in [-1, 1] (1x3x512x512), returns RGB in [-1, 1]."""

    def __init__(self, net):
        super().__init__()
        self.net = net

    def forward(self, x):
        return self.net(x, return_rgb=False, randomize_noise=False)[0]


def main(pth, out):
    if hashlib.sha256(Path(pth).read_bytes()).hexdigest() != CHECKPOINT_SHA256:
        raise SystemExit(f"{pth}: not the expected GFPGANv1.4.pth (SHA256 mismatch)")
    tmp = Path(tempfile.mkdtemp())
    GFPGANv1Clean = load_arch(tmp)
    net = GFPGANv1Clean(
        out_size=512, num_style_feat=512, channel_multiplier=2, decoder_load_path=None,
        fix_decoder=False, num_mlp=8, input_is_latent=True, different_w=True, narrow=1, sft_half=True,
    )
    ckpt = torch.load(pth, map_location="cpu", weights_only=True)
    net.load_state_dict(ckpt["params_ema"], strict=True)
    model = Restorer(net).eval()

    # Store weights as float16, compute in float32: cast each parameter's
    # values through float16 so the exported float16 copy is exact.
    with torch.no_grad():
        for prm in model.parameters():
            prm.copy_(prm.half().float())

    rng = np.random.default_rng(0)
    face = torch.from_numpy(rng.uniform(-1, 1, (1, 3, 512, 512)).astype(np.float32))
    face = torch.nn.functional.avg_pool2d(face, 9, 1, 4)  # smooth, face-like input
    with torch.no_grad():
        ref = model(face).numpy()

    fp32 = tmp / "gfpgan_fp32.onnx"
    torch.onnx.export(model, (face,), str(fp32), input_names=["input"], output_names=["output"],
                      opset_version=17, dynamo=False)

    import onnx
    from onnx import numpy_helper

    m = onnx.load(str(fp32))
    # float16 initialisers + a Cast back to float32 right where they are used.
    graph = m.graph
    new_inits, casts = [], []
    for init in list(graph.initializer):
        arr = numpy_helper.to_array(init)
        if arr.dtype != np.float32 or arr.size < 1024:
            new_inits.append(init)
            continue
        half_name = init.name + "_fp16"
        new_inits.append(numpy_helper.from_array(arr.astype(np.float16), half_name))
        casts.append(onnx.helper.make_node("Cast", [half_name], [init.name], to=onnx.TensorProto.FLOAT))
    del graph.initializer[:]
    graph.initializer.extend(new_inits)
    nodes = list(graph.node)
    del graph.node[:]
    graph.node.extend(casts + nodes)
    onnx.checker.check_model(m)
    onnx.save(m, out)

    import onnxruntime as ort

    got = ort.InferenceSession(out, providers=["CPUExecutionProvider"]).run(None, {"input": face.numpy()})[0]
    diff = np.abs(got - ref)
    print(f"ONNX vs PyTorch: mean {diff.mean():.2e}, max {diff.max():.2e} (range -1..1)")
    if diff.max() > 1e-2:
        raise SystemExit("export does not match PyTorch")
    print(f"wrote {out} ({Path(out).stat().st_size / 1e6:.1f} MB)")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
