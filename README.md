# FZ3B Edge Speech Recognition

在 Windows 上录音或打开 WAV，通过局域网把音频送到 FZ3B。板上的 Cortex-A53 和可编程逻辑协同完成中英文识别，原音与逐字稿保存在电脑上。按需下载的 Qwen3-1.7B 听写模型在本机整理文本，整个流程无需云端 API。

## [V3.0 下载](https://github.com/Geruyang/fz3b-edge-speech-recognition/releases/tag/V3.0)

| 下载文件 | 使用场景 |
| --- | --- |
| [Windows x64 公开版安装包 · 已签名](https://github.com/Geruyang/fz3b-edge-speech-recognition/releases/download/V3.0/FZ3B-Transcribe-Windows-R7-Public-Setup.exe) | 开发板已部署 R7 时，安装客户端并配置 SSH 即可转写。内含 Python 和 Qt，无需另装桌面运行库。 |
| [CPU 源码压缩包 · ARM64](https://github.com/Geruyang/fz3b-edge-speech-recognition/releases/download/V3.0/FZ3B-CPU-Source-R7.zip) | 包含板端应用、驱动和构建脚本。模型和板端运行库按 [PS 说明](ps/) 准备。 |
| [PL 位流 · Vivado BIT](https://github.com/Geruyang/fz3b-edge-speech-recognition/releases/download/V3.0/FZ3B-PL-R7.bit) | 适用于匹配的 FZ3B 参考板和 R7 设计。Linux PCAP 加载需要对应的 `sanm.pcap.bin`，请勿直接改名。 |

V3.0 沿用已验证的 VFlow R7 硬件与板端程序。公开版安装包使用 Ruyang Ge 的自签名证书，Windows 可能显示「未知发布者」。下载后可对照[发布页的 SHA-256](https://github.com/Geruyang/fz3b-edge-speech-recognition/releases/tag/V3.0) 校验文件。

默认选择「SenseVoice R7 · ZYNQ UltraScale+」和「连续识别（推荐）」。长录音会自动分批，录音过程中即可看到已完成批次的文字。单批上限 10.5 秒，录音总时长不受这个上限限制。

[首次连接与一键直连](host/README.md#连接开发板) · [构建 Windows 安装包](host/README.md#构建-windows-安装包) · [板端部署](ps/) · [性能报告 PDF](docs/FZ3B-R7-performance.pdf)

![Windows 音频经 SSH 送入 A53，由 200 MHz FPGA 复用同一计算核完成 70 层和词表投影，再由 A53 解码、返回文字](docs/architecture.svg)

[FPGA 实现](pl/) · [逐次测量](docs/measurements.csv) · [逐层计数](docs/layers.csv) · [参与开发](CONTRIBUTING.md)

## V3.0 的变化

- 转写结束后，主框直接显示整理结果。「整理」以上一轮结果为输入，「对照原稿」可核对原始转写。
- 客户端在分批时优先选取停顿，结合声音持续时间过滤静音中的短词。很轻的独立应答可能被过滤，请保留录音。
- 中文正文、列表和独立英文段分别校对。检测到漏句时保留原文或按行重试。数字、人名、单位和否定词仍请结合录音复核。
- Windows 安装包不含模型权重。首次安装时可确认下载整理模型（约 1.42 GB），下载后可离线整理，无需 API 密钥。也可跳过，日后在客户端点击「下载整理模型」。板端已部署 R7 的用户只需升级电脑客户端。

## 使用 Windows 客户端

1. **准备板卡。** 已部署 R7 的用户可直接进入下一步。首次部署请先阅读[模型打包说明](ps/model/)和[板端构建指引](ps/)，使用硬件加速前核对[目标器件](pl/)、内核、设备树、固件和驱动。仅部署到 `/run/fzspeech-sanm` 的文件会在重启后丢失。
2. **安装并配对。** 运行上方的 Windows 安装包，从板端可信终端核对 SSH 主机指纹，按[连接说明](host/README.md#连接开发板)将指纹写入本机的 `board-pin.txt`。公开版不含预设的板卡身份或登录凭据。
3. **开始转写。** 打开桌面快捷方式「FZ3B Transcribe R7 (Public)」，输入板卡地址和账户，点「预加载模型」。看到「已连接 FZ3B」后，点「开始录音」或「打开 WAV」。停止录音后会提交最后一批音频。点「打开保存位置」查看原音和文本。已配置 SSH 代理的电脑可启用[启动时自动连接](host/README.md#连接开发板)。

**从源码运行**时，请在仓库根目录用 Python 3.12 虚拟环境执行以下命令。

```powershell
python -m pip install -r requirements.txt
python -m host.edge_speech.desktop
```

## 一段中英混合录音，三条实测路径

在同一台 FZ3B 上，10.053 秒录音通过 FPGA 路径 **1.611 秒** 返回原稿，约为常规四线程 CPU 的 **3.45 倍速度**。三种配置的原稿和 21 个词元完全一致。

| VFlow R7 修订版 · 原始 V2.0 实测 | 客户端收到原稿 | 推理进程 CPU 占用 | 适合的场景 |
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
