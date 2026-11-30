#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
watch_and_capture.py — 拔插自治监测:检测到 AX7020 串口线接入后自动捕获验证

逻辑:
  1) 每秒快照 COM 口枚举,持续 WATCH_SECONDS 秒;
  2) 出现"新 COM 口"或"COM14 消失后又出现"时,视为 AX7020 串口线接入;
  3) 自动对该端口执行 serial_frame_logger --seconds 10 --verify,
     结果写入 fpga_ax7020/logs/autocapture_<时间戳>.log。

用法: python fpga_ax7020/scripts/watch_and_capture.py
"""
import datetime
import subprocess
import sys
import time
from pathlib import Path

import serial.tools.list_ports as lp

ROOT = Path(__file__).resolve().parents[2]
LOG_DIR = ROOT / "fpga_ax7020" / "logs"
import os
WATCH_SECONDS = int(os.environ.get("WATCH_SECONDS", "1800"))
BASELINE_KNOWN = {"COM3", "COM4", "COM5", "COM6", "COM7", "COM10", "COM14"}


def snapshot():
    return {p.device: (p.vid, p.pid) for p in lp.comports()
            if p.device.startswith("COM")}


def main() -> int:
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    log_path = LOG_DIR / "autocapture_watch.log"
    log = open(log_path, "a", encoding="utf-8")

    def say(msg):
        line = f"[{datetime.datetime.now():%H:%M:%S}] {msg}"
        print(line, flush=True)
        log.write(line + "\n")
        log.flush()

    say(f"watch start ({WATCH_SECONDS}s), baseline={sorted(snapshot())}")

    baseline = snapshot()
    candidate = None
    t0 = time.time()
    while time.time() - t0 < WATCH_SECONDS:
        time.sleep(1)
        cur = snapshot()
        new_ports = set(cur) - set(baseline)
        if new_ports:
            candidate = sorted(new_ports)[0]
            say(f"NEW PORT DETECTED: {candidate} hwid={cur[candidate]}")
            break
        # COM14 拔掉又插回(端口号不变)的情形:消失后重新出现
        if "COM14" not in baseline and "COM14" in cur:
            candidate = "COM14"
            say("COM14 re-appeared")
            break
        # 记录消失事件(不 break,等它回来)
        if "COM14" in baseline and "COM14" not in cur and candidate is None:
            say("COM14 disappeared (waiting for re-plug...)")
        baseline = cur

    if candidate is None:
        say("watch timeout, no port change detected")
        log.close()
        return 2

    time.sleep(2)  # 等驱动稳定
    say(f"auto-capture on {candidate} ...")
    r = subprocess.run([sys.executable, str(ROOT / "tools" / "serial_frame_logger.py"),
                        "--port", candidate, "--seconds", "10", "--verify"],
                       capture_output=True, text=True, cwd=str(ROOT))
    out = (r.stdout or "") + (r.stderr or "")
    cap_path = LOG_DIR / f"autocapture_{datetime.datetime.now():%Y%m%d_%H%M%S}.log"
    cap_path.write_text(out, encoding="utf-8")
    say(f"capture finished -> {cap_path.name}")
    tail = "\n".join(out.strip().splitlines()[-8:])
    say("---- logger tail ----\n" + tail)
    log.close()
    return 0 if "SERIAL CAPTURE: PASS" in out else 1


if __name__ == "__main__":
    raise SystemExit(main())
