#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
gen_mem_2x8x32.py — 生成 fpga_ax7020/mem2/(2×(8×32) 数字样机板级初始化文件)

确定性复算 tools/demo_2x8x32.py 的 tju 数据(同一固定种子):
  pattern_tju_2x8x32.hex — TJU 行驻留激励(2048×12bit,1 幅图像)
  dark32/gain32/cmap32.hex — demo 专用 32 通道标定表(与激励配套)
  expected_tju_512.hex    — 黄金期望(512×16bit,行主序;黄金参考 = RTL
                            仿真位级一致的金标准)
"""
import shutil
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

import demo_2x8x32 as D                                    # noqa: E402

MEM = ROOT / "fpga_ax7020" / "mem2"


def main() -> int:
    MEM.mkdir(parents=True, exist_ok=True)
    dark, gain_q, gn, off = D.make_row_calib()
    # 与 demo build 完全一致的确定性复算(tju = 索引 1)
    truths = D.SCENES["tju"]()
    raw = D.synth_adc(truths, gn, off, seed=D.SEED + 101 * 2)
    gold = D.golden_rows(raw, dark, gain_q)[0]           # (16,32)

    # 行驻留激励序(同 demo build 的 stim 排列)
    stim_rows = []
    for r in range(D.ROWS):
        for f in range(D.AVG):
            stim_rows.append(raw[f, r, :])
    stim = np.concatenate(stim_rows)
    (MEM / "pattern_tju_2x8x32.hex").write_text(
        "".join(f"{v:03x}\n" for v in stim))
    (MEM / "expected_tju_512.hex").write_text(
        "".join(f"{v & 0xFFFF:04x}\n" for v in gold.reshape(-1)))

    # 标定表(demo 目录 → mem2)
    src = ROOT / "data" / "demo2x8x32"
    for name in ("dark32.hex", "gain32.hex", "cmap32.hex"):
        shutil.copyfile(src / name, MEM / name)

    # 自检:黄金与保存的 demo 产物一致
    saved = np.load(ROOT / "results/demo_2x8x32/ref/tju_gold.npy")[0]
    assert bool((saved == gold).all()), "golden mismatch vs demo artifact!"
    print(f"pattern  : {len(stim)} samples (row-resident)")
    print(f"golden   : 512 px, row0[:6] = {gold[0][:6].tolist()}")
    print("selfcheck: golden == demo artifact ✓")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
