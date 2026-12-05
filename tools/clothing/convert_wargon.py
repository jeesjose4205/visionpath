"""Export Wargon's pinned ViT-B/16 safetensors to a batch-one LiteRT graph.

Usage: py -3.12 convert_wargon.py model.safetensors clothing_type.tflite
Requires numpy, flatbuffers and ai-edge-litert. Dense kernels use symmetric int8
storage and dynamic activation quantization. Other operators stay float32.
"""
import hashlib
import json
import struct
import sys
from pathlib import Path

import flatbuffers
import numpy as np
from ai_edge_litert import schema_py_generated as s


def convert(source, target):
    detector = source.suffix == ".npz"
    if detector:
        # Prepared using the companion script, with position embeddings resized
        # for a fixed 320-pixel input. The original Wargon path stays pinned.
        params = np.load(source)
        weight = params.__getitem__
    else:
        with source.open("rb") as f:
            if hashlib.file_digest(f, "sha256").hexdigest() != "6e24861295646225ec60be0f8e195e01bc20144fc20cf637fcd92acde23d5bea":
                raise ValueError("Unrecognized checkpoint")
            f.seek(0)
            header = json.loads(f.read(struct.unpack("<Q", f.read(8))[0]))
            offset = f.tell()

        def weight(key):
            entry = header[key]
            return np.memmap(source, mode="r", dtype="<f4", shape=tuple(entry["shape"]),
                             offset=offset + entry["data_offsets"][0])

    model = s.ModelT()
    graph = s.SubGraphT()
    graph.name = "Wargon Clothing Classifier"
    graph.tensors, graph.operators = [], []
    model.version, model.subgraphs = 3, [graph]
    model.buffers, model.operatorCodes = [s.BufferT()], []

    def tensor(shape, name, kind=s.TensorType.FLOAT32):
        t = s.TensorT()
        t.shape, t.name, t.type, t.hasRank = shape, name, kind, True
        graph.tensors.append(t)
        return len(graph.tensors) - 1

    def constant(data, name="constant", quantize=False):
        data = np.asarray(data)
        if quantize:
            scale = float(np.max(np.abs(data))) / 127
            data = np.round(data / scale).clip(-127, 127).astype("int8")
        kind = {"float32": s.TensorType.FLOAT32, "int32": s.TensorType.INT32,
                "int8": s.TensorType.INT8}[data.dtype.name]
        idx = tensor(list(data.shape), name, kind)
        t = graph.tensors[idx]
        if quantize:
            t.quantization = s.QuantizationParametersT()
            t.quantization.scale, t.quantization.zeroPoint = [scale], [0]
        t.buffer = len(model.buffers)
        buf = s.BufferT()
        buf.data = np.frombuffer(data.tobytes(), dtype="uint8")
        model.buffers.append(buf)
        return idx

    def op(name, inputs, shape, options=None, version=1):
        code = s.OperatorCodeT()
        code.builtinCode = getattr(s.BuiltinOperator, name)
        code.deprecatedBuiltinCode = min(127, code.builtinCode)
        code.version = version
        node = s.OperatorT()
        node.opcodeIndex = len(model.operatorCodes)
        model.operatorCodes.append(code)
        if options:
            node.builtinOptionsType = getattr(s.BuiltinOptions, type(options).__name__[:-1])
            node.builtinOptions = options
        out = tensor(shape, name.lower())
        node.inputs, node.outputs = inputs, [out]
        graph.operators.append(node)
        return out

    def ints(values):
        return constant(np.array(values, dtype="int32"))

    def reshape(x, shape):
        return op("RESHAPE", [x, ints(shape)], shape)

    def permute(x, order):
        return op("TRANSPOSE", [x, ints(order)], [graph.tensors[x].shape[i] for i in order])

    def dense(x, key):
        w = weight(key + ".weight")
        opts = s.FullyConnectedOptionsT()
        opts.keepNumDims = opts.asymmetricQuantizeInputs = True
        return op("FULLY_CONNECTED", [x, constant(w, key, True), constant(weight(key + ".bias"))],
                  [*graph.tensors[x].shape[:-1], w.shape[0]], opts, 9)

    def binary(name, x, y):
        return op(name, [x, y], graph.tensors[x].shape, getattr(s, name.title()+"OptionsT")())

    def norm(x, key):
        shape = graph.tensors[x].shape
        opts = s.ReducerOptionsT()
        opts.keepDims = True
        def mean(v):
            return op("MEAN", [v, ints([-1])], [*shape[:-1], 1], opts)
        centered = binary("SUB", x, mean(x))
        var = binary("ADD", mean(binary("MUL", centered, centered)), constant(np.float32(1e-12)))
        unit = binary("MUL", centered, op("RSQRT", [var], graph.tensors[var].shape))
        return binary("ADD", binary("MUL", unit, constant(weight(key+".weight"))), constant(weight(key+".bias")))

    side, hidden, heads = (320,384,6) if detector else (224,768,12)
    grid = side//16
    patches_count = grid*grid
    tokens = patches_count+1+(100 if detector else 0)
    pixels = tensor([1,side,side,3], "normalized_rgb")
    graph.inputs = [pixels]
    patches = reshape(permute(reshape(pixels,[grid,16,grid,16,3]), [0,2,4,1,3]), [1,patches_count,768])
    k = "vit.embeddings.patch_embeddings.projection"
    opts=s.FullyConnectedOptionsT()
    opts.keepNumDims=True
    x=op("FULLY_CONNECTED",[patches,constant(weight(k+".weight").reshape(hidden,768)),constant(weight(k+".bias"))],[1,patches_count,hidden],opts,5)
    concat=s.ConcatenationOptionsT()
    concat.axis=1
    initial=[constant(weight("vit.embeddings.cls_token")),x]
    if detector:
        initial.append(constant(weight("vit.embeddings.detection_tokens")))
    x=op("CONCATENATION",initial,[1,tokens,hidden],concat)
    x=binary("ADD",x,constant(weight("vit.embeddings.position_embeddings")))
    for i in range(12):
        k=f"vit.encoder.layer.{i}."
        z=norm(x,k+"layernorm_before")
        q,key,value=[permute(reshape(dense(z,k+"attention.attention."+n),[1,tokens,heads,64]),[0,2,1,3]) for n in ("query","key","value")]
        opts=s.BatchMatMulOptionsT()
        opts.adjY=True
        scores=op("BATCH_MATMUL",[q,key],[1,heads,tokens,tokens],opts)
        softmax=s.SoftmaxOptionsT()
        softmax.beta=1/8
        att=op("SOFTMAX",[scores],[1,heads,tokens,tokens],softmax)
        z=op("BATCH_MATMUL",[att,value],[1,heads,tokens,64],s.BatchMatMulOptionsT())
        x=binary("ADD",x,dense(reshape(permute(z,[0,2,1,3]),[1,tokens,hidden]),k+"attention.output.dense"))
        z=dense(norm(x,k+"layernorm_after"),k+"intermediate.dense")
        x=binary("ADD",x,dense(op("GELU",[z],[1,tokens,hidden*4],s.GeluOptionsT()),k+"output.dense"))
        if detector and i<11:
            x=binary("ADD",x,constant(weight("vit.encoder.mid_position_embeddings")[i]))
    if detector:
        selected=op("SLICE",[x,ints([0,1+patches_count,0]),ints([1,100,hidden])],[1,100,hidden])
        selected=norm(selected,"vit.layernorm")
        def head(key):
            z=selected
            for i in range(3):
                z=dense(z,key+f".layers.{i}")
                if i<2: z=op("RELU",[z],graph.tensors[z].shape)
            return z
        logits=head("class_labels_classifier")
        boxes=head("bbox_predictor")
        graph.outputs=[logits,op("LOGISTIC",[boxes],[1,100,4])]
        graph.name="Fashionpedia YOLOS garment detector"
    else:
        cls=reshape(op("SLICE",[x,ints([0,0,0]),ints([1,1,hidden])],[1,1,hidden]),[1,hidden])
        graph.outputs=[dense(norm(cls,"vit.layernorm"),"classifier")]
    builder = flatbuffers.Builder(1024)
    builder.Finish(model.Pack(builder), file_identifier=b"TFL3")
    target.write_bytes(builder.Output())


if __name__ == "__main__":
    convert(Path(sys.argv[1]), Path(sys.argv[2]))

