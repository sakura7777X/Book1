#!/usr/bin/env python3
"""把模拟器里 App 的崩溃报告摘要打到编译日志里。"""
import glob, json, os

root = os.path.expanduser("~/Library/Logs/DiagnosticReports")
print("系统里的崩溃报告：", sorted(os.path.basename(p) for p in glob.glob(root + "/**/*.ips", recursive=True)))
for path in sorted(glob.glob(root + "/**/LuminaReader*.ips", recursive=True))[-4:]:
    with open(path, encoding="utf-8", errors="replace") as file:
        header, _, body = file.read().partition("\n")
    try:
        report = json.loads(body)
    except ValueError:
        print("读不了", path)
        continue
    print("CRASH", os.path.basename(path), report.get("exception"), report.get("termination"), report.get("asi"))
    images = report.get("usedImages", [])

    def show(frames):
        for frame in frames[:32]:
            index = frame.get("imageIndex", -1)
            image = images[index].get("name", "?") if 0 <= index < len(images) else "?"
            line = f"{frame.get('sourceFile', '')}:{frame.get('sourceLine', '')}".strip(":")
            print("   ", image, frame.get("symbol", hex(frame.get("imageOffset", 0))), line)

    if report.get("lastExceptionBacktrace"):
        print("  异常抛出处：")
        show(report["lastExceptionBacktrace"])
    for thread in report.get("threads", []):
        if thread.get("triggered"):
            print("  出错的线程：")
            show(thread.get("frames", []))
