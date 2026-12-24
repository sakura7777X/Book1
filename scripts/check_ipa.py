"""检查打好的安装包能否用巨魔（TrollStore）装到 iOS 16.5 上：check_ipa.py 安装包路径"""
import os, plistlib, re, subprocess, sys, tempfile, zipfile

LIMIT = (16, 5)
# 带这些权限的 App，在 iOS 16 上要先打开“开发者模式”，或者一打开就闪退。
FORBIDDEN = [
    "get-task-allow", "task_for_pid-allow", "com.apple.system-task-ports", "com.apple.private.cs.debugger",
    "dynamic-codesigning", "com.apple.private.skip-library-validation", "com.apple.security.application-groups",
]
problems = []


def expect(ok, text):
    print("通过" if ok else "不通过", text)
    if not ok: problems.append(text)


def run(*args):
    done = subprocess.run(args, capture_output=True)
    if done.returncode: sys.exit(f"{' '.join(args)}\n{done.stderr.decode()}")
    return done.stdout


def version(text):
    return tuple(int(part) for part in str(text).split("."))[:2]


ipa = sys.argv[1]
folder = tempfile.mkdtemp()
with zipfile.ZipFile(ipa) as archive:
    expect(archive.testzip() is None, "压缩包完好")
    expect({name.split("/")[0] for name in archive.namelist()} == {"Payload"}, "最外层只有 Payload")
run("unzip", "-q", ipa, "-d", folder)
apps = [name for name in os.listdir(f"{folder}/Payload") if name.endswith(".app")]
expect(len(apps) == 1 and len(os.listdir(f"{folder}/Payload")) == 1, f"Payload 里只有一个 App：{apps}")
app = f"{folder}/Payload/{apps[0]}"
info = plistlib.load(open(f"{app}/Info.plist", "rb"))
main = f"{app}/{info['CFBundleExecutable']}"

expect(info["CFBundleIdentifier"] == "com.local.luminareader", "App 标识正确")
expect(info["CFBundlePackageType"] == "APPL" and info["CFBundleSupportedPlatforms"] == ["iPhoneOS"], "是真机版的 App")
expect(version(info["MinimumOSVersion"]) <= LIMIT, f"最低系统 {info['MinimumOSVersion']}")
expect(set(info["UIDeviceFamily"]) == {1, 2}, "支持 iPhone 和 iPad")
expect(os.access(main, os.X_OK), "主程序可执行")
expect(not os.path.exists(f"{app}/PlugIns"), "没有扩展")
expect(not os.path.exists(f"{app}/embedded.mobileprovision"), "没有带描述文件")
for item in ["Assets.car", "ReadiumCSS", "default.metallib"]:
    expect(os.path.exists(f"{app}/{item}"), f"资源在包里：{item}")
for package in ["Readium_ReadiumNavigator", "Readium_ReadiumShared"]:
    expect(os.path.isdir(f"{app}/{package}.bundle"), f"资源在包里：{package}")

binaries = []
for root, _, files in os.walk(app):
    for name in files:
        path = os.path.join(root, name)
        if name == "Info.plist" and root != app:
            nested = plistlib.load(open(path, "rb"))
            minimum = nested.get("MinimumOSVersion", "0.0")
            expect(version(minimum) <= LIMIT, f"{os.path.relpath(root, app)} 最低系统 {minimum}")
        if open(path, "rb").read(4) in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe"): binaries.append(path)
expect(main in binaries, f"可执行文件共 {len(binaries)} 个")

for path in binaries:
    name = os.path.relpath(path, app)
    archs = run("lipo", "-archs", path).decode().split()
    expect(archs == ["arm64"], f"{name} 架构 {archs}")
    commands = run("otool", "-l", path).decode()
    build = re.search(r"cmd LC_BUILD_VERSION.*?platform (\S+).*?minos (\S+)", commands, re.S)
    expect(bool(build) and build[1] in ("2", "IOS") and version(build[2]) <= LIMIT, f"{name} 面向 iOS {build and build[2]}")
    expect("cryptid 1" not in commands, f"{name} 没有加密")
    rpaths = re.findall(r"cmd LC_RPATH.*?path (\S+)", commands, re.S)
    for library in re.findall(r"cmd LC_LOAD_DYLIB\n.*?name (\S+)", commands, re.S):
        if library.startswith(("/System/Library/Frameworks/", "/usr/lib/")): continue
        spots = [library.replace("@rpath", base) for base in rpaths] if library.startswith("@rpath") else [library]
        spots = [spot.replace("@executable_path", app).replace("@loader_path", os.path.dirname(path)) for spot in spots]
        expect(any(os.path.exists(spot) for spot in spots), f"{name} 需要的库在包里：{library}")

run("codesign", "--verify", "--deep", "--strict", app)
expect(b"Signature=adhoc" in subprocess.run(["codesign", "-dv", app], capture_output=True).stderr, "是临时签名，不含任何人的证书")
rights = plistlib.loads(run("codesign", "-d", "--entitlements", "-", "--xml", app))
print("权限：", rights)
# 完全没有权限时，巨魔会补上调试权限，反而要求打开“开发者模式”。
expect(rights.get("application-identifier", "").endswith(info["CFBundleIdentifier"]), "带有自己的权限清单")
expect(not [key for key in FORBIDDEN if key in rights], "没有需要“开发者模式”或会闪退的权限")

print(f"{os.path.basename(ipa)}：{os.path.getsize(ipa) / 1e6:.1f} MB，{len(problems)} 项不通过")
sys.exit(1 if problems else 0)
