"""Converts an official Real-ESRGAN SRVGGNetCompact checkpoint (.pth), such as
realesr-general-x4v3, into an ncnn model (.param + .bin) that
realesrgan-ncnn-vulkan can run. Standard library only: no PyTorch needed.

The .pth is a zip holding a pickle plus raw tensor data. The pickle is read
with a locked-down unpickler that only allows the few names a state dict uses,
so a checkpoint can't run code.

Weights are written as float32 (ncnn tag 0), so the whole .bin is a flat array
of float32 values; the app blends two such files (denoise strength) by
interpolating every value.

Usage: python convert_srvgg.py <model.pth> <out_dir> <name>
"""
import array
import collections
import io
import pickle
import struct
import sys
import zipfile
from pathlib import Path

NUM_FEAT = 64
SCALE = 4


class _Storage:
    def __init__(self, key, numel):
        self.key, self.numel = key, numel


class _Tensor:
    def __init__(self, storage, offset, size, stride):
        self.storage, self.offset, self.size, self.stride = storage, offset, tuple(size), tuple(stride)


def _rebuild_tensor_v2(storage, offset, size, stride, *_):
    return _Tensor(storage, offset, size, stride)


class _FloatStorage:  # marker type only
    pass


class _SafeUnpickler(pickle.Unpickler):
    ALLOWED = {
        ("collections", "OrderedDict"): collections.OrderedDict,
        ("torch._utils", "_rebuild_tensor_v2"): _rebuild_tensor_v2,
        ("torch", "FloatStorage"): _FloatStorage,
    }

    def find_class(self, module, name):
        try:
            return self.ALLOWED[(module, name)]
        except KeyError:
            raise pickle.UnpicklingError(f"refusing to load {module}.{name}") from None

    def persistent_load(self, pid):
        kind, storage_type, key, _location, numel = pid
        if kind != "storage" or storage_type is not _FloatStorage:
            raise pickle.UnpicklingError(f"unsupported storage {pid!r}")
        return _Storage(key, numel)


def load_state_dict(pth):
    with zipfile.ZipFile(pth) as z:
        names = z.namelist()
        prefix = names[0].split("/")[0]
        root = _SafeUnpickler(io.BytesIO(z.read(f"{prefix}/data.pkl"))).load()
        params = root.get("params_ema") or root.get("params") or root
        out = {}
        for k, t in params.items():
            raw = array.array("f")
            raw.frombytes(z.read(f"{prefix}/data/{t.storage.key}"))
            if sys.byteorder != "little":
                raw.byteswap()
            n = 1
            for s in t.size:
                n *= s
            # Checkpoint tensors are contiguous; check rather than assume.
            expected = []
            acc = 1
            for s in reversed(t.size):
                expected.insert(0, acc)
                acc *= s
            if t.size and tuple(expected) != t.stride:
                raise ValueError(f"{k}: non-contiguous tensor")
            out[k] = (t.size, raw[t.offset:t.offset + n])
        return out


def convert(pth, out_dir, name):
    sd = load_state_dict(pth)
    convs = sorted({int(k.split(".")[1]) for k, (size, _) in sd.items() if k.endswith(".weight") and len(size) == 4})
    prelus = sorted({int(k.split(".")[1]) for k, (size, _) in sd.items() if k.endswith(".weight") and len(size) == 1})
    if len(convs) != len(prelus) + 1:
        raise ValueError(f"unexpected layout: {len(convs)} convs, {len(prelus)} PReLUs")

    layers, blob = [], 0
    bin_data = array.array("f")

    def new_blob():
        nonlocal blob
        blob += 1
        return f"b{blob}"

    layers.append(("Input", "in0", [], ["data"], ""))
    layers.append(("Split", "split0", ["data"], ["x_body", "x_skip"], ""))
    cur = "x_body"
    for i, idx in enumerate(convs):
        size, w = sd[f"body.{idx}.weight"]
        _, bias = sd[f"body.{idx}.bias"]
        out_ch, in_ch, kh, kw = size
        out = new_blob()
        layers.append(("Convolution", f"conv{i}", [cur], [out], f"0={out_ch} 1={kw} 4={kw // 2} 5=1 6={out_ch * in_ch * kh * kw}"))
        bin_data.append(0.0)  # ncnn weight tag 0 = float32 (four zero bytes)
        bin_data.extend(w)
        bin_data.extend(bias)
        cur = out
        if i < len(prelus):
            _, slope = sd[f"body.{prelus[i]}.weight"]
            out = new_blob()
            layers.append(("PReLU", f"prelu{i}", [cur], [out], f"0={len(slope)}"))
            bin_data.extend(slope)
            cur = out
    shuffled = new_blob()
    layers.append(("PixelShuffle", "shuffle", [cur], [shuffled], f"0={SCALE}"))
    layers.append(("Interp", "skip_up", ["x_skip"], ["x_up"], f"0=1 1={SCALE:.6e} 2={SCALE:.6e}"))
    layers.append(("BinaryOp", "add", [shuffled, "x_up"], ["output"], ""))

    blobs = {b for _, _, ins, outs, _ in layers for b in ins + outs}
    lines = ["7767517", f"{len(layers)} {len(blobs)}"]
    for typ, lname, ins, outs, params in layers:
        lines.append(f"{typ:<24} {lname:<24} {len(ins)} {len(outs)} {' '.join(ins + outs)} {params}".rstrip())

    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / f"{name}.param").write_text("\n".join(lines) + "\n", encoding="ascii", newline="\n")
    if sys.byteorder != "little":
        bin_data.byteswap()
    (out_dir / f"{name}.bin").write_bytes(bin_data.tobytes())
    print(f"{name}: {len(convs)} convolutions, {len(bin_data)} floats")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    convert(*sys.argv[1:])
