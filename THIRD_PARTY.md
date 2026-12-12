# 源码与依赖

未单独标注的本项目原创代码使用 [Apache License 2.0](LICENSE)。源文件已有的许可标识优先，驱动适用 [GPL-2.0](LICENSES/GPL-2.0-only.txt)，标注系统调用例外的接口同时参见 [Linux-syscall-note](LICENSES/Linux-syscall-note.txt)。标注 MIT 的设备调用代码见 [MIT](LICENSES/MIT.txt)。

下列依赖由使用者另行取得，各自的许可和使用条件继续适用。

| 用途 | 项目 |
| --- | --- |
| 识别模型 | [SenseVoice Small](https://github.com/FunAudioLLM/SenseVoice) 与 [sherpa-onnx INT8 发布包说明](ps/model/README.md)。模型使用请核对原包及[上游模型许可](https://github.com/modelscope/FunASR#license) |
| 板端运行库 | [sherpa-onnx v1.10.30](https://github.com/k2-fsa/sherpa-onnx/tree/v1.10.30)、[ONNX Runtime 1.17.1](https://github.com/microsoft/onnxruntime/tree/v1.17.1) |
| 硬件 | AMD Vivado、IP 目录、板级 Linux 和启动环境由用户准备。IP 在构建时由本机工具生成 |
| 客户端 | [Python](https://www.python.org/)、[PySide6](https://doc.qt.io/qtforpython-6/)、[Paramiko](https://www.paramiko.org/) |
| 可选整理 | [Qwen2.5-0.5B-Instruct-GGUF](https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF)、[llama.cpp](https://github.com/ggml-org/llama.cpp/releases/tag/b11865)。客户端在本机核对模型及运行文件，另存整理稿 |

本版发布源码、重建方法和测量数据。厂商工具、模型权重、运行库、录音及个人连接设置均不随代码分发。
