#!/usr/bin/env bash
# ============================================================================
# build_gcc.sh — ARM 应用直接编译(不依赖 Vitis 项目 CLI,确定性最强)
#
# 前置:fpga_ax7020/sw/build_sw.tcl 已生成平台 BSP(含 libxil.a / include);
#       FSBL 直接使用平台产物 boot/fsbl.elf。
# 用法:bash fpga_ax7020/sw/build_gcc.sh
# 产出:fpga_ax7020/sw/thz_uart_2x8x32.elf
# ============================================================================
set -e

GCC_BIN="/e/vivado/2025.2/Vitis/gnu/aarch32/nt/gcc-arm-none-eabi/bin"
GCC="$GCC_BIN/arm-none-eabi-gcc"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BOARD_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PLAT="$BOARD_DIR/sw/workspace/thz_ax7020_plat/export/thz_ax7020_plat/sw/thz_ax7020_plat"
BSP_INC="$PLAT/standalone_domain/bspinclude/include"
BSP_LIB="$PLAT/standalone_domain/bsplib/lib"
OUT_DIR="$SCRIPT_DIR"

# Vitis 的 gcc 包装器会把含空格路径当多个参数拆开 → 全部转 8.3 短路径
short() { cygpath -d "$1"; }
BSP_INC=$(short "$BSP_INC")
BSP_LIB=$(short "$BSP_LIB")
OUT_DIR=$(short "$OUT_DIR")
MAIN_C=$(short "$SCRIPT_DIR/main_2x8x32.c")
LSCRIPT=$(short "$SCRIPT_DIR/lscript.ld")

mkdir -p "$OUT_DIR/build"

FLAGS="-mcpu=cortex-a9 -mfpu=vfpv3 -mfloat-abi=hard -O2 -g"
echo ">> compile main_2x8x32.c"
"$GCC" $FLAGS -x c -I"$BSP_INC" -c "$MAIN_C" -o "$OUT_DIR/build/main.o"

echo ">> link"
"$GCC" $FLAGS -nostartfiles \
    "$OUT_DIR/build/main.o" \
    "$BSP_LIB/xil-crt0.o" "$BSP_LIB/boot.o" \
    -Wl,-T,"$LSCRIPT" \
    -Wl,--start-group -L"$BSP_LIB" -lxil -lgcc -lc -lm -Wl,--end-group \
    -Wl,--build-id=none \
    -o "$OUT_DIR/thz_uart_2x8x32.elf"

echo ">> done: $SCRIPT_DIR/thz_uart_2x8x32.elf"
"$GCC_BIN/arm-none-eabi-size.exe" "$SCRIPT_DIR/thz_uart_2x8x32.elf" || true
