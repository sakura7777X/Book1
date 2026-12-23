"""把测试截图缩小后以文字形式写进编译日志，不下载附件也能查看。"""
import base64, json, os, subprocess, sys

folder = sys.argv[1]
manifest = os.path.join(folder, "manifest.json")
tests = json.load(open(manifest)) if os.path.exists(manifest) else []
for test in tests:
    for item in test.get("attachments", []):
        name = item.get("suggestedHumanReadableName", "")
        path = os.path.join(folder, item["exportedFileName"])
        if path.endswith(".txt") and "hierarchy" in name:
            print("##[group]出错时的界面结构")
            print(open(path, encoding="utf-8", errors="replace").read()[:6000])
            print("##[endgroup]")
        # 出错时系统自动存的截图没有扩展名。
        if not path.lower().endswith((".png", ".jpg", ".jpeg", ".heic")) and "UI Snapshot" not in name:
            continue
        small = path + ".small.jpg"
        done = subprocess.run(["sips", "-Z", "1100", "-s", "format", "jpeg", "-s", "formatOptions", "62", path, "--out", small], capture_output=True)
        if done.returncode == 0:
            data = base64.b64encode(open(small, "rb").read()).decode()
            os.remove(small)
            print("@@IMG", name)
            for start in range(0, len(data), 4000):
                print("@@" + data[start:start + 4000])
            print("@@END", flush=True)
