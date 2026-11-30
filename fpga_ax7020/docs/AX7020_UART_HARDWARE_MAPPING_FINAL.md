# AX7020_UART_HARDWARE_MAPPING_FINAL.md — 板载 USB-UART 硬件映射最终判定

> 依据:ALINX 官方资料包 `D:\BaiduNetdiskDownload\AX7020_2017.4.1\`
> (`AX7020开发板原理图V2.0.pdf` 第 13 页、`ALINX黑金AX7020开发板用户手册V2.2.pdf`
> 第 6.5/6.6 节与表 6-3)。全部为原理图/手册原文证据,无推断。

## 一、已确认事实

1. 板载 USB-UART 芯片 = **Silicon Labs CP2102GM(U16)**,USB 口为 **J7(Mini-USB)**;
2. CP2102 的 UART 侧经过 **TXS0102DCUR(U27)电平转换芯片** 再接 ZYNQ
   (BANK501 VCCMIO=1.8V,CP2102 为 3.3V;R94 4.7K 为 U27 相关电阻);
3. 官方手册第 26 页引脚分配表(原文):

| 信号名称 | ZYNQ 引脚名 | ZYNQ 引脚号 | 备注 |
|---|---|---|---|
| UART_TX | **PS_MIO48_501** | B12 | Uart 数据输出 |
| UART_RX | **PS_MIO49_501** | C12 | Uart 数据输入 |

4. USB2.0(OTG)是**另一条独立链路**:USB3320C-EZK 收发器接 MIO28-39 + MIO46
   (OTG_RESETN),与 CP2102/UART 无公共引脚(手册 6.4 节、25 页引脚表)。

## 二、原理图证据(第 13 页 "Zynq-7000 UART & SD")

```
U16 CP2102GM
 ├─ D+/D-(pin4/5) ── J7 MINI_USB ── PC USB(COM14, VID 10C4:EA60)
 ├─ RXD(pin25) ←── 网络UART_TX ←─ TXS0102(U27)B侧 ←─ 1.8V侧 ← PS_MIO48(=PS UART1 TX)
 └─ TXD(pin26) ──→ 网络UART_RX ─→ TXS0102(U27)A侧 ─→ 1.8V侧 ─ PS_MIO49(=PS UART1 RX)
```

## 三、CP2102–UART 映射(任务 2 答案)

```
CP2102(U16)
 │
 +-- RXD(pin25) ←─── UART_TX 网 ── TXS0102 ── MIO48 → PS UART1 TX
 │
 +-- TXD(pin26) ───→ UART_RX 网 ── TXS0102 ── MIO49 ← PS UART1 RX
```

**板载 USB 串口接的是 PS UART1(MIO48/49),不是 UART0(MIO14/15)。**
PS_MIO14/15 在本板用于其它功能(ZC702 式 MIO14/15 复用值与 UART 无关),
原理图第 4 页 PS_MIO14_500(C5)/PS_MIO15_500(C8) 未连 UART 网络。

## 四、J5/J6 跳线功能(任务 3 答案)

官方手册第 24 页表 6-3(原文):

| J5, J6 状态 | USB 模式 | 说明 |
|---|---|---|
| 安装跳线帽 | HOST 模式 | USB 口(Type-A J3)连接鼠标/键盘等从外设 |
| 不安装跳线帽 | SLAVE 模式 | USB 口(Micro USB J4)连接电脑 |

- **J5/J6 只切换 USB3320C(USB2.0 OTG)的 Host/Slave,与 UART/CP2102 完全无关**;
- CP2102 的 Micro-USB 口是 **J7**,没有跳线,插上即用;
- 因此"是否需要跳线"的答案:**UART 通路不需要任何跳线**;J5/J6 的状态不影响串口。

## 五、对当前故障的含义(重要更新)

链路里存在此前未知的器件:**TXS0102 电平转换(U27,1.8V↔3.3V)**。
该芯片为自动方向检测型,TI 官方明确警告其用于 UART 时存在"方向闩锁"
失效模式(单侧异常电平可使其输出侧卡死/阻塞)。结合实测时间线:
- 7 月:同板同链路 COM14 正常;
- 本轮:多次 JTAG 复位/下载实验后,COM14 从"方波噪声洪流"变为"完全静默",
  而板端 UART1 始终在发送(SR=TX 激活)——与"TXS0102 方向闩锁卡死或
  VCCA/ OE 异常"的表现一致。

⚠ 由此排除项与保留项:
- UART 实例(UART1@MIO48/49):**确认正确,无需修改**(原理图级证据);
- 软件配置:**正确**(ps7_init 与 7 月验证配置逐位一致 + 寄存器终验全绿);
- 保留嫌疑:① TXS0102 方向闩锁/供电异常;② USB 线数据芯;③ CP2102
  UART 侧损坏;④ COM14 是否真为本板 J7(需拔插判定)。

## 六、下一步硬件操作建议(按命中率排序)

1. **断电后重新上电板子**(让 TXS0102 断电清除方向闩锁——仅靠 JTAG 复位
   无法复位该芯片),再跑 `python tools/serial_frame_logger.py --port COM14 --seconds 10 --verify`;
2. **拔插判定**:拔下 J7(mini-USB)线,看设备管理器 COM14 是否消失
   (消失=线/口正确;不消失=COM14 是别的设备);
3. 换一根**带数据芯的 mini-USB 线**插 J7;
4. 若仍不通,用万用表量 U27 TXS0102:VCCA(pin3)=1.8V、VCCB(pin7)=3.3V、
   OE(pin6)=高;不满足即为断点;
5. 通电后立刻用 `uart_probe_logger` / `serial_frame_logger` 验证,并告知结果,
   我随即恢复 thz_uart_app 并完成黄金比对、Viewer 实测与证据归档。
