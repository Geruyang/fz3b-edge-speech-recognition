# FZ3B 板端 · SenseVoice Small INT8

同一份 ARM64 程序有两条转写路径。纯 CPU 直接执行原模型。FPGA 路径在 A53 上完成音频特征、提示拼接和最后的文本整理，将 70 层编码和一次 25,055 类词表投影交给可编程逻辑。两条路径均使用 16 kHz 单声道录音。

```text
WAV → A53 特征和前处理 → 编码 0…49 → A53 归一化 → 编码 50…69
                                                        ↓
UTF-8 原稿 ← A53 去重与词表解码 ← PL 词表投影 ← A53 量化
```

| 入口 | 内容 |
|---|---|
| [app/vflow_next.c](app/vflow_next.c) | Windows 客户端调用的实际服务程序，支持持续会话和逐句计时 |
| [board/pl](board/pl/sensevoice_sanm/) | ARM64 设备调用和单层测试工具 |
| [driver](driver/candidates/sensevoice_sanm/) | Linux 驱动、权重预取、硬件身份检查、完成中断和故障隔离 |
| [hardware](hardware/candidates/sensevoice_sanm/kernel/) | 应用链接的本机计算参考。FPGA 实现见 [PL 工程](../pl/) |
| [model](model/) | 从原始发布包提取分层权重、词表和前处理图 |
| [reference.json](reference.json) | 实际上板的程序、硬件身份、依赖和内核导入清单 |

## 1 · 准备开发环境

在本目录运行。先按[模型说明](model/README.md)取得上游模型，保留原始文件及换行。编译所需的四份模型头由脚本生成。上游模型、Linux 内核和运行库各自遵循原项目许可，仓库不附带二进制副本。

```sh
python -m pip install -r model/requirements.txt
python model/pack.py upstream assets
python model/pack.py --verify assets
```

实际构建使用 Python 3.12、AArch64 GCC 13.4、目标 sysroot 中的 GCC 8 C++ 头与库、Ubuntu 18.04 glibc 2.27。请用目标系统的 sysroot，避免链接到开发机较新的 glibc。下列变量由开发者指向本地已有材料。

| 变量 | 所需文件 |
|---|---|
| `CROSS_COMPILE` | 可执行文件前缀，例如 `aarch64-linux-gnu-` |
| `SYSROOT` | 含 `usr/include/aarch64-linux-gnu`、`usr/include/c++/8`、`usr/lib/gcc/aarch64-linux-gnu/8` 的目标目录 |
| `SHERPA_HEADER` | [sherpa-onnx 的 C API 头](https://github.com/k2-fsa/sherpa-onnx/blob/91e090ff86f0773556059cb55183837d5687450b/sherpa-onnx/c-api/c-api.h) |
| `SHERPA_LIB` | [sherpa-onnx 1.10.30](https://github.com/k2-fsa/sherpa-onnx/releases/tag/v1.10.30) 的 `sherpa-onnx-v1.10.30-linux-aarch64-shared.tar.bz2` 解压后的 `lib` 目录，要同时包含 `libsherpa-onnx-c-api.so` 和 `libonnxruntime.so` |
| `ORT_HEADER` | [配套 ORT 1.17.1 ARM64 包](https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.17.1/onnxruntime-linux-aarch64-glibc2_17-Release-1.17.1-patched.zip) 中的 `include/onnxruntime_c_api.h` |

## 2 · 编译和离线组装

以下示例使用 POSIX shell。目标目录必须是新目录。编译脚本会核对依赖，检查 ARM64 ELF 和 glibc 版本，并逐件比较 SHA-256。`--require-identical` 要求与实板版本完全一致。工具链不同可以去掉此选项检查差异，有差异的产物须单独验证，不能直接使用参考版本的配对清单。

```sh
python build.py --cross "$CROSS_COMPILE" --sysroot "$SYSROOT" \
  --generated assets/include --lib "$SHERPA_LIB" --ort-header "$ORT_HEADER" \
  --sherpa-header "$SHERPA_HEADER" --require-identical out-cpu
python bundle.py --mode cpu --build out-cpu --assets assets --lib "$SHERPA_LIB" runtime-cpu
python bundle.py --mode cpu --verify runtime-cpu
```

FPGA 路径还需要与当前板卡相匹配的内核、设备树和 PCAP 文件。参考板使用 `4.14.0-xilinx-v2018.3 SMP mod_unload aarch64`，关闭了 `CONFIG_MODVERSIONS`。使用工厂内核已准备的头文件树和同版本、可在开发机运行的 `modpost`。确认有 `dtc` 和交叉工具链的 `nm`、`ld`、`readelf`。有完整内核源码树时也可用 [Kbuild 入口](driver/candidates/sensevoice_sanm/Makefile) 构建模块，再针对目标内核重新核验。参考方式如下。

```sh
python build.py --cross "$CROSS_COMPILE" --sysroot "$SYSROOT" \
  --generated assets/include --lib "$SHERPA_LIB" --ort-header "$ORT_HEADER" \
  --sherpa-header "$SHERPA_HEADER" --kernel "$KERNEL_HEADERS" --modpost "$MODPOST" \
  --require-identical out
python bundle.py --build out --lib "$SHERPA_LIB" --assets assets \
  --pcap "$PL_EXPORT/sanm.pcap.bin" runtime
python bundle.py --verify runtime
```

完整目录含 82 个运行文件和一份校验表。仅使用 FPGA 时，给两条 `bundle.py` 命令都加 `--mode pl` 可省去纯 CPU 整网。组装器只写本机新目录。它会拒绝与已测构建不符的文件，且不会修改板卡、安装软件、连接网络或生成设备身份标记。

工厂驱动的 `init_module` 别名会触发 GCC 属性提示。单独编译 [设备树覆盖层](driver/sanm-maintenance.dtso) 时，dtc 无法解析目标树中的数字句柄，另有单元地址与默认地址位数提示。必须把覆盖层与目标基础树合并核对。驱动使用绝对硬件地址、SPI 89、30 位 DMA 范围，以及工厂设备树里的 GPIO、FPGA Manager 和中断控制器编号。切勿直接部署到不同的基础树。

## 3 · 在目标系统运行

先尝试纯 CPU。把 `runtime-cpu` 的内容复制到目标机独立目录，保留执行权限，在该目录运行下列命令。`sample.wav` 由用户提供。示例使用四个线程和单次请求。

```sh
sha256sum -c SHA256SUMS
export LD_LIBRARY_PATH="$PWD/lib"
./sensevoice_sanm_r7_serve cpu model.int8.onnx tokens.txt sample.wav package 0 4 1 --no-spin
```

FPGA 需要独占维护窗口。参考板将运行文件放在可执行的临时目录 `/run/fzspeech-sanm`。首次加载前，按所在板卡的维护流程核对串口、启动介质和回退方法，停止占用 PL 的应用，确认旧 DMA 已排空、两路 R5 都已下线，核对现有时钟与复位所有权。先运行 `sha256sum -c SHA256SUMS`。请勿覆盖已有固件目录。

1. 将 `firmware/fzspeech/sensevoice-sanm` 暴露给内核固件查找路径，保持原目录层级。确认旧设备已经退场。通过工厂内核 configfs 应用 `sanm-maintenance.dtbo`，确认状态为 `applied`，旧节点已停用，唯一新节点是 `/fz-sanm-dma-bus/sanm-core@a0010000`。
2. **加载模块会立即触发 FPGA 配置。** 核验完成后才使用 `fz_sanm_live.ko`，参数为 `resident=0 prefetch=1`。等驱动确认四帧 D4 读回、200 MHz 计算时钟和设备就绪。运行 `./sanm_probe info > probe.json` 和 `dmesg > dmesg.log`，将这两份记录放到开发机，执行 `python check_ready.py probe.json dmesg.log` 校验同次启动的设备身份、空闲状态、计数、顺序与 CRC。不要把系统日志提交到仓库。
3. 初次验收先用 `./sanm_probe run LAYER ROWS VALID INPUT.f32 OUTPUT.f32` 逐层核对已知输入和参考输出。实测检查点是第 0、1、50 层，索引从 0 开始。输入与输出均为小端 FP32 行优先，第 0 层输入宽 560，其他输入和全部输出宽 512。检查每次作业恰好增加一个完成中断、序号递增、结果码为零，输出逐字节匹配后再测整句。
4. 示例使用已测构建 `3417ed0431c2fb2c95d9cd0d` 的小端设备号。只在实际硬件身份及短测已核对时，把同一小端号写到运行目录的 `.r7-device-id` 供客户端使用。应用仍会通过驱动核对实际身份。

```sh
export LD_LIBRARY_PATH="$PWD/lib"
./sensevoice_sanm_r7_serve pl - tokens.txt sample.wav package 70 2 1 \
  --device-id 0dcdd9952cfbc23104ed1734 --pl-ctc --tail-threads 2 --bound-norm --no-spin
```

完整请求应返回 `backend=pl`、`offloaded_layers=70`、`native_layers=0`，并完成 71 笔作业。客户端在 `--serve-wav` 模式下复用同一进程，每次写入四字节小端 WAV 长度，再发送 WAV 本体，按行读取 JSON。硬件上限为含提示在内的 192 行，客户端每段最多 168,000 个样本。命令行示例给出可用参数，正式客户端的调度配置以客户端源码为准。

驱动没有动态卸载入口。正常结束后可保持语音服务运行。若需切换，按维护流程确认 DMA 所有权和空闲状态后重启。不要在服务期间手动撤销覆盖层。超时、结果码异常或 DMA 所有权未知时，应停发请求、保留映射和日志，按板级恢复流程处理。

## 4 · 复现范围

已从原模型重新生成 80 项数据，重复交叉编译两次，每次 5 个对象文件、2 个 ARM64 可执行程序、内核模块及设备树覆盖层均与原工件逐字节相同。驱动导入表与 71 个已核对的工厂符号一致。新板型需要单独核验真实内核导出。

重跑 [PL 工程](../pl/) 可能生成不同的 XSA 或 PCAP。须保留新的硬件验证记录，重新生成相匹配的驱动冻结表和覆盖层，独立验证时钟、复位、访问范围和数值。代码内保留的 SPDX 标识适用于各自文件，特别是 GPL-2.0 驱动、Linux 系统调用接口与 MIT 设备调用代码。
