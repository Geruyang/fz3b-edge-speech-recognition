"""Build the exact R7 model assets and C headers from a local SenseVoice INT8 release."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import tempfile

import numpy as np
import onnx
from onnx import TensorProto, helper, numpy_helper


LOCK = json.loads(Path(__file__).with_name("sha256.json").read_bytes())
FROZEN_MODEL = LOCK["model.int8.onnx"]
MODEL_INPUTS = ("x", "x_length", "language", "text_norm")
PREFIX_FEATURE = "/encoder/embed/Add_1_output_0"
FRAME_MASK = "/encoder/Unsqueeze_1_output_0"
ATTENTION_MASK = "/encoder/encoders0.0/self_attn/Equal_output_0"
AFTER_NORM = "/encoder/after_norm/Add_1_output_0"
TAIL_NORM = "/encoder/tp_norm/Add_1_output_0"
PROJECTIONS = ("qkv", "out", "expand", "contract")
PROJECTION_PATHS = ("self_attn/linear_q_k_v", "self_attn/linear_out",
                    "feed_forward/w_1", "feed_forward/w_2")
PARAMETERS = ([f"{key}_scale" for key in PROJECTIONS] +
              [f"{key}_zero" for key in PROJECTIONS] +
              ["norm1_eps", "norm2_eps", "norm1_gamma", "norm1_beta", "norm2_gamma", "norm2_beta"] +
              [f"{key}_bias" for key in PROJECTIONS] + ["filter_weight"])


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def check_file(path, key):
    actual = digest(path)
    require(actual == LOCK[key], f"SHA-256 mismatch for {key}: {actual}")


def text_file(path, text):
    # The release ABI embeds a hash of the original CRLF-formatted manifest.
    path.write_text(text, encoding="ascii", newline="\r\n")


def parameters(nodes, initializers, scope, width):
    def constant(name):
        return numpy_helper.to_array(initializers[name])

    result = {}
    for name, projection in (("qkv", "self_attn/linear_q_k_v"),
                             ("out", "self_attn/linear_out"),
                             ("expand", "feed_forward/w_1"),
                             ("contract", "feed_forward/w_2")):
        node = nodes[scope + projection + "/MatMul_quant"]
        bias = nodes[scope + projection + "/Add"]
        weight, zero = map(constant, (node.input[1], node.input[3]))
        require(weight.dtype == np.uint8 and zero.dtype == np.uint8, "wrong weight storage")
        require(zero.ndim == 0, "expected one weight zero point")
        scale_name = node.input[1].removesuffix("_quantized") + "_scale"
        result.update({
            name + "_weight": weight,
            name + "_scale": constant(scale_name),
            name + "_zero": zero,
            name + "_bias": constant(bias.input[0]),
        })
    for name in ("norm1", "norm2"):
        norm = scope + name
        result[name + "_gamma"] = constant(nodes[norm + "/Mul"].input[1]).reshape(-1)
        result[name + "_beta"] = constant(nodes[norm + "/Add_1"].input[1]).reshape(-1)
        eps = nodes[norm + "/Constant_1"].attribute[0].t
        result[name + "_eps"] = numpy_helper.to_array(eps)
    result["filter_weight"] = constant(nodes[scope + "self_attn/fsmn_block/Conv"].input[1])[:, 0, :]
    require(result["qkv_weight"].shape == (width, 1536), "bad QKV shape")
    require(result["filter_weight"].shape == (512, 11), "bad FSMN filter shape")
    return result


def asset(path):
    return {"file": path.name, "bytes": path.stat().st_size, "sha256": digest(path)}


def scope_for(index):
    if index == 0:
        return "/encoder/encoders0.0/"
    if index < 50:
        return f"/encoder/encoders.{index - 1}/"
    return f"/encoder/tp_encoders.{index - 50}/"


def value_for(nodes, scope, path):
    return nodes[scope + path].output[0]


def align64(length):
    return (length + 63) & ~63


def freeze_bank(path, coeff, width):
    weights = [coeff[key + "_weight"] for key in PROJECTIONS]
    packed = np.concatenate([weight.reshape(weight.shape[0], -1, 16).transpose(1, 0, 2).ravel()
                             for weight in weights])
    sums = np.concatenate([weight.sum(axis=0, dtype=np.int32) for weight in weights]).astype("<i4")
    params = np.concatenate([coeff[key].astype("<f4").ravel() for key in PARAMETERS])
    param_fields = []
    words = 0
    for key in PARAMETERS:
        data = coeff[key]
        param_fields.append({"name": key, "word_offset": words, "shape": list(data.shape)})
        words += data.size
    parts = {}
    with path.open("wb") as stream:
        for label, values in (("weights", packed), ("sums", sums), ("params", params)):
            parts[label] = {"offset": stream.tell(), "bytes": values.nbytes, "items": values.size}
            stream.write(values.tobytes())
            stream.write(bytes(align64(values.nbytes) - values.nbytes))
    require(words == (12394 if width == 560 else 12298), f"incorrect params at {path}")
    return {**asset(path), **parts, "param_fields": param_fields}


def verify_layer(nodes, initializers, scope, width, tensor, output):
    coeff = parameters(nodes, initializers, scope, width)
    require(nodes[scope + "norm1/Cast"].input[0] == tensor, f"norm1 input mismatch at {scope}")
    attention = nodes[scope + ("Add" if width == 512 else "Mul")]
    if width == 512:
        require(value_for(nodes, scope, "norm1/Cast") in attention.input,
                f"missing attention residual at {scope}")
    require(nodes[scope + "norm2/Cast"].input[0] == attention.output[0],
            f"normalization skips attention output at {scope}")
    require(value_for(nodes, scope, "norm2/Cast") in output.input and
            value_for(nodes, scope, "Mul_1") in output.input,
            f"missing FFN residual at {scope}")
    require(nodes[scope + "self_attn/Cast"].input[0] == ATTENTION_MASK and
            nodes[scope + "self_attn/Reshape_3"].input[0] == FRAME_MASK,
            f"attention or FSMN mask mismatch at {scope}")
    require(nodes[scope + "self_attn/Transpose_4"].name.startswith(scope),
            f"missing attention layout at {scope}")
    residual_filter = nodes[scope + "self_attn/fsmn_block/Conv"]
    attributes = {attr.name: onnx.helper.get_attribute_value(attr) for attr in residual_filter.attribute}
    require(len(residual_filter.input) == 2 and attributes == {
        "dilations": [1], "group": 512, "kernel_shape": [11], "pads": [0, 0], "strides": [1]},
        f"unexpected FSMN attributes at {scope}: {attributes}")
    require(residual_filter.input[0] == value_for(nodes, scope, "self_attn/pad_fn/Pad"),
            f"FSMN does not consume padded frames at {scope}")
    weight_sources = []
    for key, projection, expected in zip(PROJECTIONS, PROJECTION_PATHS,
                                         ((width, 1536), (512, 512), (512, 2048), (2048, 512))):
        path = scope + projection
        matmul = nodes[path + "/MatMul_quant"]
        require(matmul.op_type == "MatMulInteger" and coeff[key + "_weight"].shape == expected,
                f"unexpected quantized projection at {path}")
        require(coeff[key + "_bias"].shape == (expected[1],) and
                coeff[key + "_scale"].shape == () and float(coeff[key + "_scale"]) > 0,
                f"incorrect bias or quantization at {path}")
        weight_sources.append({"projection": key, "matrix_shape": list(expected),
                               "weight": matmul.input[1], "weight_zero": matmul.input[3],
                               "weight_scale": matmul.input[1].removesuffix("_quantized") + "_scale",
                               "bias": nodes[path + "/Add"].input[0]})
    for key in ("norm1", "norm2"):
        size = width if key == "norm1" else 512
        require(coeff[key + "_gamma"].shape == (size,) and coeff[key + "_beta"].shape == (size,) and
                coeff[key + "_eps"].size == 1 and float(coeff[key + "_eps"].item()) > 0,
                f"incorrect normalization at {scope}{key}")
    require(all(np.isfinite(arr).all() for arr in coeff.values()), f"nonfinite parameter at {scope}")
    return coeff, weight_sources


def freeze(model_path, destination, banks, headers):
    model = onnx.load(model_path)
    graph = model.graph
    require(tuple(value.name for value in graph.input) == MODEL_INPUTS, "unexpected model inputs")
    require([value.name for value in graph.output] == ["logits"], "unexpected model output")
    nodes = {node.name: node for node in graph.node}
    initializers = {item.name: item for item in graph.initializer}
    scopes = {"/".join(node.name.split("/")[:3]) + "/" for node in graph.node if
              re.match(r"^/encoder/(encoders0|encoders|tp_encoders)\.\d+/", node.name)}
    require(scopes == {scope_for(i) for i in range(70)}, "unexpected SANM layer count or scope")

    destination.mkdir()
    banks.mkdir(parents=True)
    headers.mkdir()
    layers = []
    previous = PREFIX_FEATURE
    for index in range(70):
        scope = scope_for(index)
        width = 560 if index == 0 else 512
        boundary = "Add" if index == 0 else "Add_1"
        result = nodes[scope + boundary]
        if index == 50:
            require(nodes["/encoder/after_norm/Cast"].input[0] == previous, "wrong after_norm input")
            previous = AFTER_NORM
        coeff, sources = verify_layer(nodes, initializers, scope, width, previous, result)
        bank = freeze_bank(banks / f"layer-{index:02}.bin", coeff, width)
        layers.append({"index": index, "scope": scope, "input": previous, "output": result.output[0],
                       "width": width, "attention_residual": width == 512,
                       "frame_mask": FRAME_MASK, "attention_mask": ATTENTION_MASK,
                       "projection_sources": sources, **bank})
        previous = result.output[0]
    require(nodes["/encoder/tp_norm/Cast"].input[0] == previous, "wrong tp_norm input")

    annotations = {entry.name: entry for entry in graph.value_info}
    for name, width in ((PREFIX_FEATURE, 560), (AFTER_NORM, 512), (TAIL_NORM, 512),
                        *((layer["output"], 512) for layer in layers)):
        annotated = onnx.helper.make_tensor_value_info(name, onnx.TensorProto.FLOAT, ["N", "F", width])
        if name in annotations:
            annotations[name].CopyFrom(annotated)
        else:
            graph.value_info.append(annotated)
    extractor = onnx.utils.Extractor(model)
    files = {}
    cuts = {
        "prefix": (MODEL_INPUTS, (PREFIX_FEATURE, FRAME_MASK, ATTENTION_MASK)),
        "mid": ((layers[49]["output"],), (AFTER_NORM,)),
        "tail-01": ((layers[0]["output"], FRAME_MASK, ATTENTION_MASK), ("logits",)),
        "tail-50": ((layers[49]["output"], FRAME_MASK, ATTENTION_MASK), ("logits",)),
        "tail-70": ((layers[69]["output"],), ("logits",)),
    }
    for name, (inputs, outputs) in cuts.items():
        partition = extractor.extract_model(list(inputs), list(outputs))
        # Preserves sherpa's graph model metadata, including CMVN and the language and ITN IDs.
        for item in model.metadata_props:
            partition.metadata_props.add().CopyFrom(item)
        onnx.checker.check_model(partition)
        path = destination / f"{name}.onnx"
        # The R7 driver expects a manifest covering all five historical
        # graph cuts. Regenerate every cut but store only the two runtime files.
        data = partition.SerializeToString()
        files[name] = {"file": path.name, "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                       "inputs": inputs, "outputs": outputs}
        if name in ("prefix", "mid"):
            path.write_bytes(data)
        if name == "prefix":
            build_interface(partition, headers)
        elif name == "tail-70":
            build_ctc(partition, banks, headers)
        del data, partition

    manifest = {
        "format": "sensevoice-sanm-v1-le-payload-aligned64",
        "model_sha256": FROZEN_MODEL, "source_onnx_opsets": {o.domain: o.version for o in model.opset_import},
        "tensors": {"prefix": PREFIX_FEATURE, "frame_mask": FRAME_MASK, "attention_mask": ATTENTION_MASK,
                    "after_norm": AFTER_NORM, "tp_norm": TAIL_NORM, "logits": "logits"},
        "row_limit_including_prompts": 192,
        "projection_order": PROJECTIONS,
        "weight_bytes": sum(layer["weights"]["bytes"] for layer in layers),
        "bank_bytes": sum(layer["bytes"] for layer in layers),
        "layers": layers, "graphs": files,
    }
    text_file(destination / "manifest.json", json.dumps(manifest, indent=2) + "\n")
    header = headers / "sanm_asset_identity.h"
    layout = ("    {%d, %d, %d},\n" % (layer["bytes"], layer["sums"]["offset"], layer["params"]["offset"])
              for layer in layers)
    text_file(header, '#pragma once\n'
              f'#define SANM_EXPECTED_MODEL_SHA256 "{FROZEN_MODEL}"\n'
              f'#define SANM_EXPECTED_MANIFEST_SHA256 "{digest(destination / "manifest.json")}"\n'
              'static const struct { size_t bytes, sums, params; } sanm_asset_layout[] = {\n'
              + "".join(layout) + "};\n")


def build_interface(source, output):
    """Supply the shape and frontend metadata used by the Sherpa C interface."""
    dimensions = helper.make_tensor("unused_logits_shape", TensorProto.INT64, [3], [1, 1, 25055])
    logits = helper.make_tensor_value_info("logits", TensorProto.FLOAT, ["N", "F", 25055])
    graph = helper.make_graph([helper.make_node("ConstantOfShape", [dimensions.name], ["logits"])],
                              "sensevoice_sanm_interface", list(source.graph.input), [logits], [dimensions])
    interface = helper.make_model(graph, ir_version=source.ir_version, opset_imports=source.opset_import)
    for entry in source.metadata_props:
        interface.metadata_props.add().CopyFrom(entry)
    onnx.checker.check_model(interface)
    raw = interface.SerializeToString()
    header = output / "sanm_interface.h"
    text_file(header, "#pragma once\nstatic const unsigned char sanm_interface_onnx[] = {\n" +
                      "".join("    " + ", ".join(str(b) for b in raw[i:i+24]) + ",\n"
                              for i in range(0, len(raw), 24)) + "};\n")


def encode(weights, bias, wz):
    features, classes = weights.shape
    tiles = (classes + 15) // 16
    padded = np.full((features, tiles * 16), wz, dtype=np.uint8)
    padded[:, :classes] = weights
    words = padded.reshape(features, tiles, 16).transpose(1, 0, 2).tobytes()
    summed = padded.sum(axis=0, dtype="<u4")
    meta = np.zeros((tiles, 32), dtype="<u4")
    biases = np.zeros(tiles * 16, dtype="<f4")
    biases[:classes] = bias
    meta[:, :16] = biases.view("<u4").reshape(tiles, 16)
    meta[:, 16:] = summed.reshape(tiles, 16)
    return words + meta.tobytes()


def build_ctc(net, banks, headers):
    """Prepare 16-column CTC tiles, per-class metadata and CPU quantization."""
    quant, scale, gemm, cast, mul, add = net.graph.node[-6:]
    require([node.op_type for node in [quant, scale, gemm, cast, mul, add]] ==
            ["DynamicQuantizeLinear", "Mul", "MatMulInteger", "Cast", "Mul", "Add"], "unexpected CTC graph")
    values = {item.name: numpy_helper.to_array(item) for item in net.graph.initializer}
    # The PL bank uses the published unsigned representation, zero code 136.
    weights = values[gemm.input[1]]
    zero = values[gemm.input[3]].item()
    bias = values["ctc.ctc_lo.bias"]
    require(weights.dtype == np.uint8 and weights.shape == (512, 25055) and zero == 136 and
            bias.shape == (25055,) and np.isfinite(bias).all(), "unexpected CTC tensors")
    (banks / "vocab.bin").write_bytes(encode(weights, bias, zero))
    text_file(headers / "ctc_bias_data.h",
              "/* Exact C hexadecimal floats from the qualified signed CTC bias. */\n"
              "static const float ctc_bias[25055] __attribute__((aligned(64))) = {\n" +
              "".join("    " + ", ".join(float(v).hex() + "f" for v in bias[i:i+8]) + ",\n"
                      for i in range(0, len(bias), 8)) + "};\n")

    # Keep only the CPU preprocessing before the PL vocabulary projection.
    outputs = [helper.make_tensor_value_info(quant.output[0], TensorProto.UINT8, ["N", "F", 512]),
               helper.make_tensor_value_info(quant.output[2], TensorProto.UINT8, []),
               helper.make_tensor_value_info(scale.output[0], TensorProto.FLOAT, [])]
    del net.graph.node[-4:]
    del net.graph.output[:]
    net.graph.output.extend(outputs)
    used = {key for node in net.graph.node for key in node.input}
    needed = [tensor for tensor in net.graph.initializer if tensor.name in used]
    del net.graph.initializer[:]
    net.graph.initializer.extend(needed)
    del net.graph.value_info[:]
    onnx.checker.check_model(net, full_check=True)
    prefix = net.SerializeToString()
    text_file(headers / "ctc_prefix_data.h", "static const unsigned char ctc_prefix_data[] = {\n" +
              "".join("    " + ",".join(map(str, prefix[i:i+24])) + ",\n"
                      for i in range(0, len(prefix), 24)) + "};\n")


def verify(folder, pl_only):
    checked = 0
    for key in LOCK:
        if key == "model.int8.onnx" and pl_only:
            continue
        check_file(folder / key, key)
        checked += 1
    return checked


def build(source, target, pl_only):
    if target.exists():
        raise FileExistsError(f"Choose a new output directory: {target}")
    for key in ("model.int8.onnx", "tokens.txt"):
        check_file(source / key, key)
    target.parent.mkdir(parents=True, exist_ok=True)
    # Publish only after the generated assets have passed every identity check.
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        stage = Path(tmp) / "assets"
        stage.mkdir()
        model = source / "model.int8.onnx"
        freeze(model, stage / "package", stage / "firmware/fzspeech/sensevoice-sanm", stage / "include")
        shutil.copyfile(source / "tokens.txt", stage / "tokens.txt")
        if not pl_only:
            shutil.copyfile(model, stage / model.name)
        checked = verify(stage, pl_only)
        stage.rename(target)
    return checked


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("source", type=Path, help="Directory containing model.int8.onnx and tokens.txt")
    cli.add_argument("output", type=Path, nargs="?", help="New destination directory")
    cli.add_argument("--pl-only", action="store_true", help="Do not copy the CPU model to the output")
    cli.add_argument("--verify", action="store_true", help="Verify the given output directory in place")
    args = cli.parse_args()
    if args.verify == (args.output is not None):
        cli.error("Specify SOURCE OUTPUT for a build or --verify OUTPUT to verify")
    count = (verify(args.source, args.pl_only) if args.verify else
             build(args.source, args.output, args.pl_only))
    print(f"Verified {count} SHA-256 digests including 70 SANM banks and 25,055 CTC classes.")
