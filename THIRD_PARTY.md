# 源码与依赖

未单独标注的本项目原创代码使用 [Apache License 2.0](LICENSE)。源文件已有的许可标识优先，驱动适用 [GPL-2.0](LICENSES/GPL-2.0-only.txt)，标注系统调用例外的接口同时参见 [Linux-syscall-note](LICENSES/Linux-syscall-note.txt)。标注 MIT 的设备调用代码见 [MIT](LICENSES/MIT.txt)。

V3.0 公开版 Windows 安装包附带桌面运行依赖。经用户确认后联网下载 [Qwen3-1.7B Dictation Polish v2.1 + DPO](https://huggingface.co/liangyue36/qwen3-1.7b-dictation-polish-GGUF/tree/cb88e5c04aa523699d26231276bc8c14653b893d) Q6_K。安装包不含任何模型权重。模型许可见安装目录 polish-model/LICENSE.txt，llama.cpp 许可见 LICENSES/llama-LICENSE.txt。板端模型、板端运行库和厂商工具需另行准备。

| 用途 | 项目 |
| --- | --- |
| 识别模型 | [SenseVoice Small](https://github.com/FunAudioLLM/SenseVoice) 与 [sherpa-onnx INT8 发布包说明](ps/model/README.md)。模型使用请核对原包及[上游模型许可](https://github.com/modelscope/FunASR#license) |
| 板端运行库 | [sherpa-onnx v1.10.30](https://github.com/k2-fsa/sherpa-onnx/tree/v1.10.30)、[ONNX Runtime 1.17.1](https://github.com/microsoft/onnxruntime/tree/v1.17.1) |
| 硬件 | AMD Vivado、IP 目录、板级 Linux 和启动环境由用户准备。IP 在构建时由本机工具生成 |
| 客户端 | [Python](https://www.python.org/)、[PySide6](https://doc.qt.io/qtforpython-6/)、[Paramiko](https://www.paramiko.org/) |
| 可选整理 | [Qwen2.5-0.5B-Instruct-GGUF](https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF)、[llama.cpp](https://github.com/ggml-org/llama.cpp/releases/tag/b11865)。客户端在本机核对模型及运行文件，另存整理稿 |

## V3.0 发布文件

Windows 安装包使用 CPython 3.12.14，许可见安装目录的 `runtime/LICENSE.txt`。[PySide6 6.8.3](https://code.qt.io/cgit/pyside/pyside-setup.git/tag/?h=v6.8.3) 和 [Qt 6.8.3](https://download.qt.io/archive/qt/6.8/6.8.3/single/) 以动态库形式使用，适用 [LGPL v3](LICENSES/LGPL-3.0-only.txt) 和其中引用的 [GPL v3](LICENSES/GPL-3.0-only.txt)。库和插件可用兼容版本替换。多媒体依赖包含 [FFmpeg 7.1](https://ffmpeg.org/releases/ffmpeg-7.1.tar.xz)。[Paramiko 3.5.1](https://github.com/paramiko/paramiko/tree/3.5.1) 与其他 Python 依赖的许可随包保存在 `runtime/Lib/site-packages` 下各自的发行目录中。

CPU 源码包对应仓库的 `ps/`，各文件适用上方列出的项目及驱动许可。PL 位流是参考板的已实现设计，涉及的 AMD IP 和工具适用各自条款。发布文件不包含开发板登录资料或个人录音。
