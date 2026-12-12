# 由 SenseVoice Small INT8 重建 R7 模型文件

在开发电脑上运行。脚本不联网，不需要连接板卡，也不使用录音。请从 [sherpa-onnx 的 SenseVoice INT8 发布包](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2) 取得模型，按包内 `LICENSE` 和[模型授权说明](https://github.com/modelscope/FunASR?tab=readme-ov-file#license) 使用。代码仓库的许可不涵盖上游模型。

发布包的 SHA-256 为 `7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e`。解压后找到同时含有 `model.int8.onnx` 与 `tokens.txt` 的目录。下例用 `upstream` 表示这个目录。

## 生成与验证

在本目录使用 Python 3.12 的独立环境。请使用新输出目录，保留完整文件名和换行符。

```sh
python -m pip install -r requirements.txt
python pack.py upstream assets
python pack.py --verify assets
```

生成前核对两个源文件的 SHA-256。生成后比对 [sha256.json](sha256.json) 中的 80 项记录。全部通过后才将结果放入 `assets`。只需 FPGA 转写时，可在生成、校验两条命令中都加上 `--pl-only`，省去输出的 239,233,841 字节 CPU 模型，核对其余 79 项。输入仍需要这份模型。

| 输出 | 用途 |
|---|---|
| `include/*.h` | ARM64 应用的四份编译期数据头，保留在开发电脑 |
| `package/prefix.onnx`、`package/mid.onnx` | 板端输入准备和第 50 层后的归一化 |
| `firmware/fzspeech/sensevoice-sanm/layer-00.bin` 到 `layer-69.bin` | 驱动读取的 70 组分层权重、列和、尺度与参数 |
| `firmware/fzspeech/sensevoice-sanm/vocab.bin` | CTC 投影的 25,055 列权重与元数据，按 16 列排列 |
| `tokens.txt`、`model.int8.onnx` | 两种模式共用的词表和纯 CPU 模式所需的整网 |
| `package/manifest.json` | 与驱动核对的布局和摘要，保留在开发电脑 |

清单记录原始五处网络切分。为了保持驱动校验值一致，生成时还会在内存中计算三个历史切分的摘要，仅保存当前应用使用的两份 ONNX 图。生成的清单和头文件固定使用 CRLF，以便不同系统重建相同的字节。替换模型或词表后需要重新核验驱动、应用与硬件的一致性。
