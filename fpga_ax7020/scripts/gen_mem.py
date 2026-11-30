#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
gen_mem.py — 生成 fpga_ax7020/mem/ 下的全部初始化文件

内容:
  dark.hex / gain.hex / channel_map.hex   —— data/calib/ 原样拷贝(不改数据)
  pattern_moving_target.hex               —— data/rtl_in/12_moving_target.hex 原样拷贝
                                             (4 帧 × 32 通道,热点 (0,0)->(1,2)->(2,4)->(3,6))
  expected_frame.hex                      —— 32 个 16-bit 处理后像素(4 帧平均),
                                             由现有 Python 黄金参考模型
                                             (tools/reference_model.py)计算,
                                             与 RTL 逐位一致,供 iverilog 板级
                                             TB 与联调脚本三方核对。

用法: python fpga_ax7020/scripts/gen_mem.py   (在仓库根目录或任意位置)
"""
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]          # THz_FPGA_Imaging_PoC/
sys.path.insert(0, str(ROOT / "tools"))

import thz_config as C                              # noqa: E402
from reference_model import load_calib, process_frames  # noqa: E402

import numpy as np                                  # noqa: E402

MEM_DIR = ROOT / "fpga_ax7020" / "mem"
DATASET = "12_moving_target"


def main() -> int:
    MEM_DIR.mkdir(parents=True, exist_ok=True)

    # 1) 标定表原样拷贝
    for name in ("dark.hex", "gain.hex", "channel_map.hex"):
        shutil.copyfile(C.CALIB_DIR / name, MEM_DIR / name)
        print(f"copy  {name}")

    # 2) 测试模式激励原样拷贝
    shutil.copyfile(C.RTL_IN_DIR / f"{DATASET}.hex", MEM_DIR / "pattern_moving_target.hex")
    print(f"copy  pattern_moving_target.hex  (<- data/rtl_in/{DATASET}.hex)")

    # 3) 黄金期望帧(与 RTL 位级一致)
    df = np.genfromtxt(C.RAW_DIR / f"{DATASET}.csv", delimiter=",",
                       skip_header=1, dtype=np.int64)
    nf = int(df[:, 0].max()) + 1
    raw = np.zeros((nf, C.NUM_CHANNELS), dtype=np.int64)
    raw[df[:, 0], df[:, 1]] = df[:, 2]

    dark, gain_q, cmap = load_calib()
    expected = process_frames(raw, dark, gain_q,
                              polarity=C.POLARITY,
                              avg_frames=C.AVG_FRAMES, cmap=None)[0]
    assert expected.shape == (C.NUM_CHANNELS,)
    lines = [f"{int(v) & 0xFFFF:04x}" for v in expected]
    (MEM_DIR / "expected_frame.hex").write_text("\n".join(lines) + "\n")
    print(f"write expected_frame.hex   golden 32 px: {lines[:8]} ...")
    print("hotspots(expect px0/10/20/30 high):",
          [int(expected[i]) for i in (0, 10, 20, 30)])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
