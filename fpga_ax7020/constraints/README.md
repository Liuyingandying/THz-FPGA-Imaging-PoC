# constraints/ — 约束文件说明(THz_FPGA_AX7020)

## 第一阶段(方案C:PS UART1 传输)——无用户 PL 引脚约束

第一阶段 PL 侧**零用户引脚**:时钟/复位来自 PS(FCLK_CLK0 / FCLK_RESET0_N),
AXI 走 PS M_AXI_GP0 内部互连,数据出口是 PS UART1(MIO48/49,板上 USB-UART)。
因此本目录在第一阶段为空(此结构与已验证的触觉识别 fc_lif_system 工程一致,
该工程 constrs_1 同样为空集且 13 次板级测试全通过)。

时序约束由 BD 自动生成(PS7 + 协议转换器 + module reference,
单时钟域 FCLK_CLK0 = 102.222222 MHz)。

## 第二阶段(可选:纯 PL UART 直出扩展口)

若切换为 PL 内 uart_tx 直出板扩展口,需在本目录新增 XDC,至少包含:

1. UART TX 输出引脚(PACKAGE_PIN + IOSTANDARD LVCMOS33,按 AX7020 原理图
   扩展口引脚号——本地无已验证引脚资料,需查 ALINX AX7020 用户手册);
2. 若改用板载 200MHz 差分时钟替代 FCLK:SYS_CLK_P/N 引脚约束 + MMCM 分频。

PC 端协议与 Viewer 无需任何改动(同一 72 字节帧格式)。
