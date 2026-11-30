#!/usr/bin/env bash
# ============================================================================
# board_bringup_and_capture.sh — 断电重启后的一次性板级验证(顺序锁死)
#
# 用法:bash fpga_ax7020/scripts/board_bringup_and_capture.sh [COM口,默认COM14]
#
# 流程:xsct 下载(FPGA bit -> FSBL -> thz_uart_app)→ 立即串口捕获 8s
#       → 黄金参考逐位比对。两步间无人工延迟,抓取时流一定在发送。
# ============================================================================
set -e
cd "$(cd "$(dirname "$0")/../.." && pwd)"   # 仓库根

PORT="${1:-COM14}"

echo "======== [1/2] JTAG 下载(PL bit + FSBL + app) ========"
"E:/vivado/2025.2/Vitis/bin/xsct.bat" fpga_ax7020/scripts/run_board.tcl

echo ""
echo "======== [2/2] 串口捕获与黄金比对(${PORT}) ========"
python tools/serial_frame_logger.py --port "$PORT" --seconds 8 --verify
