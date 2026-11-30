"""Make a static-shape Piper variant for QNN HTP experiments.

Fixes batch=1 / phonemes=N, then removes zero-length Slice outputs that only
feed Concat (shape math in the stochastic duration predictor). QNN HTP refuses
zero-sized StridedSlice outputs at compile time.

    python make_piper_static.py models/en_US-lessac-medium.onnx 256
"""

import sys
from pathlib import Path

import onnx
from onnxruntime.tools.symbolic_shape_infer import SymbolicShapeInference

src = Path(sys.argv[1])
n_ph = int(sys.argv[2]) if len(sys.argv) > 2 else 256
m = onnx.load(str(src))
for i in m.graph.input:
    for d in i.type.tensor_type.shape.dim:
        if d.dim_param == "batch_size":
            d.dim_value = 1
        elif d.dim_param == "phonemes":
            d.dim_value = n_ph

mi = SymbolicShapeInference.infer_shapes(m, auto_merge=True, guess_output_rank=True)
vi = {v.name: v for v in mi.graph.value_info}
zero = set()
for n in mi.graph.node:
    if n.op_type == "Slice" and n.output[0] in vi:
        dims = [d.dim_value if d.HasField("dim_value") else None for d in vi[n.output[0]].type.tensor_type.shape.dim]
        if 0 in dims:
            zero.add(n.output[0])

removed = 0
for n in m.graph.node:
    if n.op_type == "Concat":
        keep = [x for x in n.input if x not in zero]
        if len(keep) != len(n.input):
            removed += len(n.input) - len(keep)
            del n.input[:]
            n.input.extend(keep)
dead = {n.name for n in m.graph.node if n.op_type == "Slice" and n.output[0] in zero}
nodes = [n for n in m.graph.node if n.name not in dead]
del m.graph.node[:]
m.graph.node.extend(nodes)

out = src.with_name(src.stem + f".static{n_ph}.onnx")
onnx.save(m, str(out))
print(f"removed {removed} zero-length concat inputs, {len(dead)} slices -> {out}")
