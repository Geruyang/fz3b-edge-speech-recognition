# VFlow R7 · SenseVoice 加速器

一套 200 MHz 的计算核依次处理 70 层 SANM，再复用阵列完成 CTC 词表投影。驱动通过作业控制器提交数据和权重地址。七路存储接口共用一个 128 位 HP0 端口，控制接口单独运行在 100 MHz。

本目录可以独立复制。项目代码只依赖这里提供的源码和本机安装的 Vivado IP 库。生成过程不连接板卡，不改启动卡。

## 从这里开始

在本目录运行。推荐 Python 3.10 以上，仅用标准库。除源码和既有工件核验外，请先将 Vivado 2026.1 的程序目录加入当前终端的 PATH，安装 Zynq UltraScale+ 器件支持。参考环境是 Windows x64 和 Python 3.12。Windows 上建议使用较短的工作路径。

```sh
python build.py verify
python build.py simulate ../work/row
python build.py generate ../work/bd
python build.py build ../work/full
```

每条命令都可单独运行。后三条分别使用一个全新的输出目录，重跑时另选空路径。无需先执行 `generate` 才能执行 `build`。

| 命令 | 检查范围 |
| --- | --- |
| `verify` | 按 SHA-256 核对 74 个计算核输入文件、1 个作业控制模块、时钟、约束、仿真与平台脚本。按原始清单重新计算 96 位构建号。 |
| `simulate` | XSim 逐项对照 26 个行写入用例，覆盖 171 行正常写入、4 KiB 跨界、背压、非法参数、错误响应、中止和连续作业。 |
| `generate` | 从源码打包 IP，建立平台并生成连接。核对 75 个交付文件、七路监视连线、硬件身份、IRQ、地址范围和生成的顶层连线。 |
| `build` | 从上述源码重新生成平台、综合、布局布线并检查资源、时钟、时序、布线完整性、关键 CDC 和 DRC，随后导出 BIT、XSA 与 PCAP。 |

`build` 的平台报告位于工作目录的 `r/`。输出位于 `export/`，包含 `sanm.bit`、`sanm.xsa`、`sanm.pcap.bin` 和新建的 `build.json`。发布或上板前还需人工查看时序、CDC、DRC、方法学及相关警告，根据实际导出文件配对驱动，再做单层数值与整句回归。生成时 Vivado 会提示监视信号覆盖接口连接，脚本逐项比对生成的 Verilog，确保内核、互联和监视器取自同一根信号线。

## 哪些结果已经验证

参考设计的构建号为 `3417ed0431c2fb2c95d9cd0d`。器件选择为 `xazu3eg-sfvc784-1-i`，参考板为 FZ3B。时钟来自 D4 上的 25 MHz 输入，引脚电平为 LVCMOS18。该配置只适用于已核对的板卡和启动环境。PS 初始化、DDR 训练和启动固件由匹配的系统提供。

| 封存整平台的布线后结果 | 实际值 | 项目上限 |
| --- | ---: | ---: |
| LUT | 58,668 | 62,000 |
| FF | 55,188 | 110,000 |
| BRAM36 | 161 | 180 |
| DSP | 183 | 320 |

原布线的建立、保持、脉宽余量分别是 +0.009、+0.010 和 +1.000 ns。建立余量很小，重建时应以新报告为准。发布整理时重新跑了源码核验、写入仿真和独立平台生成。整平台时序与资源数字来自已上板的封存构建。

所附 `manifest.json` 保存了计算核的原始输入清单，父版本只以摘要标识。`reference.json` 记录原始导出文件、布线检查点及本次重建脚本的摘要。为保持字节一致，请保留本目录的 `.gitattributes`。Vivado 的硬件描述会记录时间戳，顶层 Verilog 含工具和主机注释。生成检查会排除 XML 顶层时间戳和 Verilog 文件头注释，再比较内容。导出的 BIT 和 XSA 包含构建信息，重新生成时二进制哈希可能变化。

如果已有原封存导出文件，可将三份文件置于同一目录执行以下核验。它会比较独立 BIT 与 XSA 内嵌配置，检查硬件交接、字节序和 PCAP，并要求三份文件都与原封存哈希一致。

```sh
python build.py check-export ../original-export
```

## 读代码的顺序

1. [平台连接](platform/build.tcl) 从 [PS 配置](platform/ps.tcl) 建立控制口和 DDR 通路。[管脚约束](platform/d4.xdc) 与 [时钟模块](platform/clocking.sv) 决定时钟来源。作业状态和硬件身份经 [作业控制器](rtl/shell/fz_sanm_job.sv) 传递。
2. [调度器](rtl/core/sanm_native_scheduler.sv) 驱动 [计算引擎](rtl/diagnostic/generated/sanm_native_engine.sv)。可从 [矩阵阵列](rtl/matrix/sanm_matrix.sv)、[注意力](rtl/attention/sanm_attention_actor.sv)、[时域滤波](rtl/filter/sanm_filter_actor.sv)、[归一化](rtl/norm/sanm_norm_actor.sv) 和 [CTC](rtl/ctc/sanm_ctc_job.sv) 分别跟进数据。
3. [投影控制](rtl/diagnostic/extrema/sanm_dense_actor.sv) 对 V 投影选用专门的行写入方式。[行写入器](rtl/bus/sanm_native_row_write.sv) 等到整行四个数据拍都能供给后才请求首个写地址，避免占住共享写通路等待下游。跨页时同一行的剩余分段仍能继续。对应的[仿真测试](tests/tb_row_write.sv) 可独立运行。
4. [布线脚本](platform/strict-implementation.tcl) 采用与实板相同的时序优先策略。[交接检查](platform/handoff.py) 会核对控制地址 0xA0010000、七路主接口到 HP0 低 1 GiB 窗口的映射和完成中断。

本入口用于复现固定输入。修改 RTL、约束、模型或接口时，请建立新的构建号和验证基准，并同步更新 PS 驱动配对。原 ID 和参考哈希只标识这一版。
