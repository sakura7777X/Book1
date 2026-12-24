# LuminaReader

iOS 16.5+ 的本地电子书阅读器：读 TXT 和 EPUB，纸感排版，菜单是自己用 Metal 画的“液态玻璃”。
没有账号、没有广告、没有统计，书和进度只存在自己的设备上。

## 功能

- **书架**：双列或多列封面墙；TXT 自动生成封面；按最近阅读 / 最近导入 / 书名排序；搜索书名和作者；长按可重命名、删除。
- **导入**：从“文件”App 选 `.txt`、`.epub`，或在别的 App 里“用 LuminaReader 打开”。TXT 会自动识别 UTF-8、GBK/GB18030、Big5、Shift_JIS、UTF-16。
- **阅读**：四套主题（柔纸、羊皮、松烟、墨夜），可调字号、行距、页边距、字体；“仿真”（纸跟着手指卷起来）、“覆盖”和“滑动”三种翻页，TXT 与 EPUB 都能用；左右点按、滑动、音量键、外接键盘都能翻页。
- **排版**：首行缩进两字、连续标点挤压、避头尾、两端对齐、章节扉页。
- **标注**：长按选字，可高亮、写批注、复制、查系统词典；右上角加书签。
- **字体**：苹方 / 宋体 / 楷体，另可导入自己的 `.ttf`、`.otf`。
- **统计**：每本书和总的阅读时长；放着 5 分钟不动会自动停表。

## 安装到 iPhone

安装包在仓库的 [发布页](https://github.com/sakura7777X/Book1/releases/latest)，文件名是 `LuminaReader.ipa`。

- **有巨魔（TrollStore）**：手机上下载后，在“文件”里长按它，选“共享”→“TrollStore”→“Install”。不用证书，不会过期。巨魔支持到 iOS 16.6.1，另有 16.7 RC 和 17.0；本 App 最低 iOS 16.5。
- **没有巨魔**：先用自己的 Apple ID 签名，常见工具有 Sideloadly、AltStore。免费 Apple ID 签的包 7 天后需要重签，重签不会丢书。

云端每次编译都会用 `scripts/check_ipa.py` 按巨魔的要求检查安装包：架构、最低系统、权限、资源是否齐全。

## 自己编译

需要一台装有 Xcode 26 或更新版本的 Mac。

```bash
brew install xcodegen
xcodegen generate            # 按 project.yml 生成 LuminaReader.xcodeproj
open LuminaReader.xcodeproj  # 选自己的开发者账号（Signing & Capabilities）后运行
```

只要一个安装包：

```bash
xcodegen generate
scripts/build_ipa.sh         # 结果在 build/ipa/LuminaReader.ipa
```

Xcode 26 起，编译玻璃着色器的工具要单独装一次：`xcodebuild -downloadComponent MetalToolchain`。
也可以直接运行 `scripts/generate.sh`，它会把 XcodeGen 和这个工具都准备好。

跑测试：

```bash
scripts/ci.sh build && scripts/ci.sh unit && scripts/ci.sh ui
```

云端每次都会在 iOS 26.5 模拟器上跑全部单元测试和界面测试；iOS 16.4 模拟器（苹果没有提供 16.5 的）与 EPUB 界面流程在提交说明里带 `[ios16]`、`[epub]` 或手动运行时跑。
模拟器测不了的有：音量键、震动、真机帧率与发热。

增删文件或改依赖时只改 `project.yml`，再执行 `xcodegen generate`；工程文件不进仓库。

## 结构

```text
Sources/
  App/            启动、依赖容器、打开与退出阅读页
  Core/           数据模型、数据库（GRDB / SQLite）、主题、编码识别、字体登记、音量键
  Engines/        统一引擎协议；TXT（mmap + CoreText）；EPUB（Readium）；PageTurn（仿真翻页）
  LiquidGlass/    背景采样、Dual-Kawase 模糊、折射着色器、玻璃视图与滑块
  Features/       书架、阅读页与各玻璃面板、设置
Resources/        图标、EPUB 样式表、随包字体目录
Tests/            单元测试、界面测试、示例书（scripts/make_fixtures.py 生成，内容原创）
```

## 与规格书不同的地方

| 规格书 | 实际做法 | 原因 |
| :--- | :--- | :--- |
| 引入 `ReadiumAdapterGCDWebServer`，EPUB 经本机 HTTP 服务器显示 | 没有引入 | Readium 3.9 起已弃用它，翻页器自带离线读取方式，不必再在手机里开一个服务器 |
| Xcode 15.4 | 云端用 Xcode 26，最低系统仍是 iOS 16.5 | GitHub 的苹果编译机已不提供 15.4；`UIDesignRequiresCompatibility` 已打开，避免新系统自动套上它自己的玻璃样式 |
| 数据表只有 4 张 | 多了 `bookmarks`（书签）和 `book_search`（书架搜索，FTS5） | 顶栏有书签按钮、技术栈要求 FTS5，但原表结构里没有对应的表 |
| 默认 18.5pt 时 iPhone 每行 20–24 字 | 默认值照规格（18.5pt、边距 24pt），实际每行约 18–20 字 | 两个要求在 393pt 宽的屏幕上不能同时成立；把字号调到 16pt 左右即可达到 20 字以上 |
| 编码按固定优先级检测 | 在优先级之上再比较常用字占比 | 只按优先级，Big5 和日文常会被误判成 GB18030 |
| 引擎协议 | 增加了书签摘要、清除选区、点按划线、到头提示等几个方法 | 菜单和气泡需要这些信息，仍只依赖协议 |
| 宋体、楷体“零体积即用” | 系统没有预装时（模拟器上两款都没有），会在你点选时向苹果下载一次 | 这是系统自带的字体下载机制，也是 App 唯一可能联网的地方 |

仿真翻页是规格书之外增加的。EPUB 的仿真与覆盖是先给这一页拍照、再让照片动起来，所以往回翻时比 TXT 慢一点点才跟手。系统里打开“减弱动态效果”后不会卷纸。

搜索只搜书架上的书名和作者，没有做书内全文搜索。

规格书技术表里提到 PDF / CBZ，但各阶段都没有相应要求，数据库格式也只有 `epub` 和 `txt`，因此没有做。

## 许可

代码以仓库中的 [AGPL-3.0](LICENSE) 发布。依赖：Readium Swift Toolkit（BSD-3-Clause）、GRDB.swift（MIT）。
