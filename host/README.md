# FZ3B 语音转写客户端 · V3.0

Windows 客户端支持麦克风录音和 PCM WAV 文件。默认使用「SenseVoice R7 · ZYNQ UltraScale+」与「连续识别（推荐）」。软件仍以 `r7-pl` 调用同一条板端加速路径。

## 安装公开版

下载 [Windows x64 安装包](https://github.com/Geruyang/fz3b-edge-speech-recognition/releases/download/V3.0/FZ3B-Transcribe-Windows-R7-Public-Setup.exe)，按当前用户安装。软件自带桌面运行环境，无需另装 Python。安装包使用 Ruyang Ge 的自签名证书，Windows 可能提示未知发布者。可用 `Get-FileHash -Algorithm SHA256 文件路径` 对照 [V3.0 发布页](https://github.com/Geruyang/fz3b-edge-speech-recognition/releases/tag/V3.0) 的摘要。

## 连接开发板

先按[板端说明](https://github.com/Geruyang/fz3b-edge-speech-recognition/tree/V3.0/ps)准备 R7 应用、模型和对应固件。客户端会连接已部署的板卡。若只部署到 `/run/fzspeech-sanm`，重启后需要重新部署。

1. 从可信的板端终端运行 `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub -E sha256`，核实 SSH 服务器实际提供的密钥。若服务器使用其他密钥，请核对相应公钥。
2. 把完整的 `SHA256:…` 指纹单独写入 `launch.pyw` 旁的 `board-pin.txt`。安装版默认位置为 `%LOCALAPPDATA%\Programs\FZ3B-Transcribe-R7-Public\board-pin.txt`。也可设置优先级更高的 `FZ3B_HOST_PIN` 环境变量。主机指纹通过校验后才会进行身份认证。
3. 安装版打开桌面快捷方式「FZ3B Transcribe R7 (Public)」。便携版双击 `FZ3B-Transcribe.cmd`，源码版从仓库根目录运行 `python -m host.edge_speech.desktop`。
4. 填写板卡地址和用户名。IPv6 链路本地地址需附带 `%网卡编号`。输入密码或留空使用 SSH 代理，点「预加载模型」。出现「已连接 FZ3B」后即可录音或打开 WAV。客户端不会把密码写入设置。

**一键直连**适用于已在 SSH 代理中加载密钥的电脑。配置好主机指纹后，可在 PowerShell 中试用，替换示例地址和用户名。

```powershell
$env:FZ3B_ADDRESS = '192.0.2.10'
$env:FZ3B_USER = 'root'
$env:FZ3B_AUTOCONNECT = '1'
& "$env:LOCALAPPDATA\Programs\FZ3B-Transcribe-R7-Public\FZ3B-Transcribe.cmd"
```

以上变量只对当前终端及其子进程生效。若要从桌面快捷方式直连，请将同名变量配置为 Windows 用户环境变量，并重新登录。自动连接遇到暂时的网络故障会每 5 秒重试，最多等待约 3 分钟。指纹不符或认证失败时会停止重试。可用 `python -m host.edge_speech.desktop --manual` 或开始菜单的「FZ3B Transcribe R7 (Public Manual)」跳过自动连接。

## 录音和转写

选择麦克风，按 **Ctrl+R** 开始或停止录音。按 **Ctrl+O** 打开已有 WAV。录音过程中窗口会显示音量、时长和已返回的文字。停止后会发送剩余音频并核对样本数。点「打开保存位置」查看用户文档目录下的 `FZ3B 转写` 文件夹。连接失败时本机继续录音，稍后可重新打开保存的 WAV。

| 转写模式 | 何时提交音频 |
| --- | --- |
| 连续识别（推荐） | 每批最多 10.5 秒，优先在停顿处分批，结束时提交尾段，短暂停顿不会触发切分 |
| 智能分段 · 中英混合 | 根据底噪和停顿判断起句位置，保留起句前的短缓冲 |
| 长停顿后分段 | 遇到较长停顿时切分 |

三种模式的单批上限均为 10.5 秒。批间识别上下文独立，原音连续保存。首次从旧默认设置升级时切换到连续识别，此后会记住实际转写时选择的模式。

板端 CPU 有常规和速度优先两档，后者可能占用接近四个核心。空闲 60 秒后客户端释放会话。若出现 `SANM device open failed`，先确认其他窗口已释放板端设备，再检查驱动和板端部署。

## 构建 Windows 安装包

在 Windows x64 上准备 Python 3.12 和 Inno Setup 6，确保 `ISCC.exe` 在 PATH 中。在仓库根目录使用全新的依赖目录和输出目录。

```powershell
python -m pip install --target build/qt PySide6==6.8.3
python -m pip install --target build/ssh paramiko==3.5.1
python -m tools.package_desktop dist/FZ3B-Transcribe-Windows-R7 --qt build/qt --ssh build/ssh
ISCC.exe tools/r7_setup.iss
```

`dist` 下会生成便携目录、ZIP 和 `FZ3B-Transcribe-Windows-R7-Public-Setup.exe`。本地构建默认不签名。请从干净的构建目录打包，避免将个人连接资料、录音及签名材料放入分发目录。分发前请核对[第三方依赖及许可](https://github.com/Geruyang/fz3b-edge-speech-recognition/blob/V3.0/THIRD_PARTY.md)。

## 可选的本地整理

公开版随附 llama.cpp，不含模型权重。安装时可选择 hf-mirror.com 第三方镜像或 Hugging Face 原站，点击「同意并下载」后获取 Qwen3-1.7B Dictation Polish（约 1.42 GB）。下载可暂停续传，SHA-256 校验通过后才会启用。静默安装或选择「暂不下载」仍可正常转写，之后可在客户端点击「下载整理模型」。已校验通过的模型会复用。

勾选自动整理后，主框直接显示结果。「复制结果」复制当前文字，「整理」继续处理上一轮结果，取消时保留当前文字。原稿和 .整理.txt 分开保存。「查看模型建议」可人工复核、编辑和另存。可运行 runtime\\python.exe -B tools/r7_polish/replay.py 原稿.txt 离线重整。

源码构建默认不打包模型。按[校验表](https://github.com/Geruyang/fz3b-edge-speech-recognition/blob/V3.0/docs/qwen-manifest.json)准备 llama.cpp ZIP，执行 python -m tools.package_qwen downloads qwen。再按[模型说明](https://github.com/Geruyang/fz3b-edge-speech-recognition/blob/V3.0/docs/dictation-model.md)将 system_prompt.txt、LICENSE.txt 和 NOTICE.md放入 polish-model，打包命令加上 --qwen qwen --polish polish-model。已自行准备旧版 GGUF 的用户可在启动前设置 FZ3B_POLISH_MODEL=legacy 可切回旧模型。
