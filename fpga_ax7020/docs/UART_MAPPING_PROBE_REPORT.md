# UART_MAPPING_PROBE_REPORT — AX7020 板载 UART 双路探针报告

> 生成时间:2026-09-17 深夜。实验遵守约束:未修改 THz RTL/AXI 寄存器/
> Viewer/Python parser/UART 协议;探针位于独立目录 `fpga_ax7020/uart_dual_probe/`;
> JTAG 下载流程与主工程一致(reset → ps7_init → dow → con)。

## 一、实验目的

确认 AX7020 板载 CP2102 USB-UART 实际连接 PS UART0(MIO14/15)还是
PS UART1(MIO48/49),解释"ARM 应用正常发送但 COM14 无数据"的现象。

## 二、软件配置(探针程序)

| 项 | 值 |
|---|---|
| 程序 | `fpga_ax7020/uart_dual_probe/uart_dual_probe.c`(纯寄存器直写,无 printf/stdout) |
| UART0 | 0xE0000000,115200 8N1,BAUDGEN=124/BAUDDIV=6 |
| UART1 | 0xE0001000,115200 8N1,BAUDGEN=124/BAUDDIV=6 |
| 发送内容 | 启动横幅 + 每 500ms `UART0_TEST\r\n` 与 `UART1_TEST\r\n` |
| UART0 MIO 复用 | SLCR 写入由 `-DPROBE_UART0_MIO` 编译开关控制(见第六节) |
| 下载流程 | reset ARM → ps7_init(保留当前 THz bitstream)→ dow 探针 → con |

## 三、测试结果(2026-09-17 深夜实测)

| 探针 | 上板状态 | PC 端结果 |
|---|---|---|
| UART1(0xE0001000) | ✅ 运行;此前最小单路测试已 DAP 终验:MIO_PIN_48/49=UART1 复用、电平位移器=0xF、UART1 时钟使能、CR=使能、BAUD=124/6,SR=TX 激活持续移位 | COM14 = **0 字节** |
| UART0(0xE0000000) | ✅ 运行(默认构建未写 UART0 MIO 复用,原因见第六节) | COM14 = **0 字节** |
| COM5(CH343, 1A86:55D3) | — | 持续输出 `[GIF]/[STAT]` 文本,**与本板两核全停/复位/重烧 bitstream 均无关 → 第三方设备** |
| COM10(ESP32, 303A:1001) | — | 被其他程序占用 |

另:最小单路测试(仅 UART1)期间 DAP 直读 `PC=0x001040EC`(应用循环内)、
`SR=0x1E18`(TX 激活非空)——**PS UART1 确实在 115200 上连续移位输出**。

## 四、COM 端口结果

| COM | VID:PID | 判定 |
|---|---|---|
| COM14 | 10C4:EA60(CP2102) | 双路探针期间 **0 字节**;早前曾出现与板子状态无关的方波噪声(0x5A/0x2B 恒定单字节洪流,后自行消失) |
| COM5 | 1A86:55D3(CH343) | 桌上其他设备的 GIF 演示 |
| COM10 | 303A:1001(ESP32) | 被其他程序占用 |

## 五、最终判断

1. **软件配置全部正确**:UART1@MIO48/49 的复用/时钟/电平位移/波特率/使能
   每一位都经 DAP 直读验证,且与触觉识别工程(2026-07 在本板 COM14 验证
   通信成功的配置)逐位一致;UART0 探针亦无输出(默认未复用引脚,属预期)。
2. **断点在物理层**:PS UART1 TX(MIO48)→ CP2102 RX → USB → PC 链路中,
   至少一处物理断开。候选:板上 UART 口与电脑之间的 USB 线(数据芯损坏/
   纯供电线)、板载 CP2102 UART 侧损坏、板上 UART 选择跳线未接、或 COM14
   并非本板 CP2102(拔插判定实验未完成,无法完全排除)。
3. UART 实例**无需修改**:UART1@MIO48/49 是 7 月实测可工作的路径,且
   ALINX 模板与本工程配置一致;换成 UART0 不会修复物理断点。

## 六、UART0 复用值说明(双探针收尾所需)

ps7_init 由 PS 配置决定;本工程按 ALINX 模板只启用了 UART1,故 ps7_init
不含 UART0 的 MIO 复用值。为双探针补齐 UART0@MIO14/15 的权威值,任选其一:
1. 从 ALINX AX7020 原理图确认 CP2102 实接的 UART/引脚组,再在
   `fpga_ax7020/ip/ps_config_alinx.tcl` 副本中把 UART0 设为对应 MIO 组,
   用 Vivado 重导 XSA,从生成 ps7_init 提取 `0xF8000738/0xF800073C` 值;
2. 拿到后以 `-DMIO14_UART0_VAL=0x???? -DMIO15_UART0_VAL=0x????` 重新编译
   `uart_dual_probe`(代码已就绪,SLCR 写入受 `#ifdef` 保护)。
(2026-09-17 的生成尝试:Vivado 写出的 2025.2 新格式 XSA 仅含元数据,
Vitis 对其 platform generate 报 "Current Hardware Design is not set",
已记录于 docs/BOARD_DEBUG_LOG.md。)

## 七、下一步建议(硬件侧,按命中率排序)

1. 更换一根**确认完好的 USB 数据线**(充电线无数据芯)插 COM14 对应板口;
2. **拔插判定**:拔掉该 USB 线 → 设备管理器观察 COM14 是否消失
   (消失=确实是本板;不消失=COM14 是别的设备,需找到本板串口真正插在哪);
3. 检查板上 **UART 选择跳线/焊桥**(部分批次 AX7020 在 MIO 与 CP2102 间有
   选择器件),并核对板上串口插座丝印;
4. 终极手段:**外接 USB-TTL 小板**(3.3V TTL!)——板扩展口 MIO48→小板 RX,
   MIO49←小板 TX,共 GND;插入电脑后把新 COM 号告诉我;
5. 任一动作使 `uart_probe_logger` 打印 `UART0_TEST/UART1_TEST` 或
   `serial_frame_logger` 打印 `SERIAL CAPTURE: PASS` 后,我立即恢复
   thz_uart_app 并完成黄金比对、Viewer 实测与全部证据归档。
