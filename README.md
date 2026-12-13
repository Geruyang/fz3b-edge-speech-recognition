# FZ3B Edge Speech Recognition

在 Windows 上录音或打开 WAV，通过局域网把音频送到 FZ3B。板上的 Cortex-A53 和可编程逻辑协同完成中英文识别，原音与逐字稿保存在电脑上。可选的本地 Qwen 能整理标点，整个流程无需云端 API。

**桌面客户端 V2.0.2 · 板端 V2.0 / VFlow R7**

默认选择「SenseVoice R7 · ZYNQ UltraScale+」和「连续识别（推荐）」。长录音会自动分批，录音过程中即可看到已完成批次的文字。单批上限 10.5 秒，录音总时长不受这个上限限制。

[首次连接与一键直连](host/README.md#连接开发板) · [构建 Windows 安装包](host/README.md#构建-windows-安装包) · [板端部署](ps/) · [性能报告 PDF](docs/FZ3B-R7-performance.pdf)

![Windows 音频经 SSH 送入 A53，由 200 MHz FPGA 复用同一计算核完成 70 层和词表投影，再由 A53 解码、返回文字](docs/architecture.svg)

[FPGA 实现](pl/) · [逐次测量](docs/measurements.csv) · [逐层计数](docs/layers.csv) · [参与开发](CONTRIBUTING.md)

## 使用 Windows 客户端

1. **准备板卡。** 按[模型打包说明](ps/model/)和[板端构建指引](ps/)跑通 CPU。硬件加速还需[重建 Vivado 工程](pl/)并核对内核、设备树、固件和驱动。仅部署到 `/run/fzspeech-sanm` 的文件会在重启后丢失。V1.0 的 Zipformer 驱动及位流不能混用。
2. **配置连接。** 从板端可信终端核对 SSH 主机指纹，按[连接说明](host/README.md#连接开发板)将指纹写入本机的 `board-pin.txt`。公开仓库提供源码和打包脚本，需自行准备板卡配置、运行库及模型。
3. **启动客户端。** 在仓库根目录用 Python 3.12 虚拟环境运行以下命令。

```powershell
python -m pip install -r requirements.txt
python -m host.edge_speech.desktop
```

输入板卡地址和账户，点「预加载模型」。看到「已连接 FZ3B」后，点「开始录音」或「打开 WAV」。停止录音后会提交最后一批音频。点「打开保存位置」查看原音和文本。已配置 SSH 代理的电脑可启用[启动时自动连接](host/README.md#连接开发板)。

## 一段中英混合录音，三条实测路径

在同一台 FZ3B 上，10.053 秒录音通过 FPGA 路径 **1.611 秒** 返回原稿，约为常规四线程 CPU 的 **3.45 倍速度**。三种配置的原稿和 21 个词元完全一致。

| V2.0 · VFlow R7 修订版 | 客户端收到原稿 | 推理进程 CPU 占用 | 适合的场景 |
| --- | ---: | ---: | --- |
| 200 MHz FPGA + A53 | **1.611 s** | 10.0% | 日常转写，给其他板端任务留出 CPU |
| A53 四线程 | 5.559 s | 339.8% | 纯软件对照，等待时允许工作线程休眠 |
| A53 四线程 · 速度优先 | 5.507 s | 398.5% | 允许接近满核占用的专用测试 |

同一段 16 kHz 单声道 WAV，每档在同一会话跑 8 次，取后 7 次中位数。从 Windows 发送整段音频计时，到客户端解析原稿为止。CPU 占用按单核 100% 计。会话初始化、录音时长和可选的 Qwen 整理另计。单条样本用于延迟与一致性核验，未测得跨语料识别率。

### 为什么这块 FPGA 能装下 70 层

只在片上实现一套共享计算核。大部分权重留在 DDR，当前层执行时，驱动预取下一层数据。编码结束后复用阵列完成 25,055 类 CTC 投影。每句共 71 笔硬件作业。A53 处理声学特征、层间衔接和最终解码。

参考板布线使用 58,668 LUT、55,188 FF、161 BRAM36 和 183 DSP。200 MHz 建立余量仅 +0.009 ns，更换板卡或重新综合后请重新核对时序。详细数据见[封存硬件记录](pl/reference.json)与[分阶段实测](docs/benchmark.json)。

## 测试与复现

**没有开发板也可以运行测试。** 在 Python 3.12 环境执行以下命令。离线检查覆盖音频分段、尾样本、会话复用、身份拒绝和硬件输入哈希。

```sh
python -m pip install pytest
python check.py
```

安装 `requirements.txt` 里的桌面依赖后，测试还会检查默认模式、升级时的设置迁移及自动连接。可选的本地 Qwen 见[客户端说明](host/README.md#可选的本地整理)。

**复测自己的音频。** 把 `$env:FZ3B_ADDRESS` 设为自己的板卡地址，选取不超过 10.5 秒的 16 kHz 单声道 PCM WAV。工具提示输入密码，也可加 `--agent` 使用 SSH 代理。输出含逐次时延和音频摘要，省略原稿。

```powershell
python benchmark.py $env:FZ3B_ADDRESS sample.wav --engine r7-pl
python benchmark.py $env:FZ3B_ADDRESS sample.wav --engine r7-cpu
python benchmark.py $env:FZ3B_ADDRESS sample.wav --engine r7-cpu-fast
```

## 一起把它做得更好

欢迎带着录音切段的边界用例、性能对照、驱动修订或 RTL 测试来参与。先读[贡献指南](CONTRIBUTING.md)。保留了 [V1.0 历史发布](https://github.com/Geruyang/fz3b-edge-speech-recognition/releases/tag/V1.0) 供已有设备回查。

项目原创代码默认使用 [Apache-2.0](LICENSE)。驱动及已单独标注的源文件按各自许可使用。模型和外部依赖见[第三方说明](THIRD_PARTY.md)。
