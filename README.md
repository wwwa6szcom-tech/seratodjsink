# DJ NB · 一款牛逼惨的助手 · 0.2.0-alpha

为 macOS 上的 Serato DJ Pro 用户开发的免费、开源、本地优先 DJ 工具箱。一个 SwiftUI 主程序、两个隔离模块：**SKIN**（原 SHADY SKIN 主题设计）和 **FLOW**（原 SHADY FLOW 智能选曲）。默认简体中文，支持英文界面。MIT 许可证。

[English](README_EN.md) · [原主题模块说明](docs/SHADY-SKIN-README.md) · [兼容性与测试](docs/INTEGRATION.md)

## DMG 安装（Apple Silicon Mac，无终端）

打开 [GitHub Actions](https://github.com/wwwa6szcom-tech/seratodjsink/actions)，找到最新成功的 DJ NB macOS 构建，在 Artifacts 下载 **DJ-NB-AppleSilicon-full-DMG**，解压 ZIP 并打开其中的 `DJ-NB-arm64-full.dmg`。拖入 Applications 即可。完整 AI 版内置 Python、Tk、NumPy、FFmpeg、FFprobe 和本地 AST 模型与推理运行库；无需安装第三方运行环境。较小的 base 版内置基础分析依赖，默认元数据分类，不含 AI 模型。若构建尚未成功，安装包尚未发布。

目前构建目标为 M 系列芯片、macOS 13+，仍需真机验收；ad-hoc 签名不等于 Apple 公证。先验证来源与 SHA-256，勿关闭 SIP 或 Gatekeeper。详见映像中的安装说明。主题备份和曲库缓存沿用原路径。AI 版请在 FLOW 点击「离线 AI 曲风」启用内置分类模型，建议演出前分析。

## 源码安装（开发者，Apple Silicon / Intel Mac）

目标 macOS 13+、Xcode 15+（Swift 5.9+）、Python 3.10–3.12（推荐 python.org 的 Python 3.12，含 Tk），以及 FFmpeg。安装 Xcode Command Line Tools 后，在 Mac 终端执行：

```bash
git clone -b integration/shady-dj https://github.com/wwwa6szcom-tech/seratodjsink.git
cd seratodjsink
# 若已安装 Homebrew：
brew install ffmpeg
# 必要时用 PYTHON=/path/to/python3.12 指定带 Tk 的解释器
bash scripts/install.sh
```

脚本在本机创建独立 Python venv、安装 NumPy、编译 SwiftUI 程序并打开 `dist/DJ NB.app`，可手动拖到 Applications。运行环境位于 `~/Library/Application Support/SHADY DJ/FlowRuntime`（为兼容旧版故意保留原路径）；曲库缓存和主题备份也继续使用原数据目录，无需迁移。应用文件名为 `DJ NB.app`，DMG 输出为 `DJ-NB.dmg`。应用不是经过 Apple 公证的正式发行版，**不需要关闭 Gatekeeper 或 SIP**。不使用 sudo，也不修改 Serato。

只构建主题编辑器及 Flow 入口：`bash scripts/build-app.sh`；DMG：`bash scripts/build-dmg.sh`。build-app.sh 仅生成源码开发版，须本地 Python 环境；build-dmg.sh 构建自包含 DMG（默认 full，参数 base 可构建较小版）。CI 安装包内置运行时，无需终端安装。开发者可直接运行 `swift run DJ-NB`。

## DJ NB · SKIN：主题编辑与安全还原

保留原 SwiftUI 编辑器、六个独立背景、完整左右唱片图片、透明度/缩放/偏移、模拟旋转、主题导入导出、自动备份、默认主题一键还原与历史版本恢复，原数据目录 `~/Library/Application Support/SHADY SKIN/` 不变。

**仍为独立原创主题预览，不是 Serato 原生皮肤注入工具。** 原生主题应用没有验证的接口，未实现。主题恢复只作用于本工具。Serato 安装检测只读。

## DJ NB · FLOW：智能曲库与演出

在主程序侧栏点击“智能选曲 / 演出”，打开独立 Flow 窗口：
1. 点击“扫描音乐文件夹”或“导入 Serato”，选择本地/外置盘音乐目录或 Serato 曲库。
2. 从标签、Serato 可读字段、文件夹分类；支持 Hip-Hop、Trap、Drill、Boom Bap、G-Funk、R&B、Jersey Club、Afrobeats、Reggaeton、House 等。无法可靠判断时显示“待确认”。
3. 优先使用已有 BPM/调性，否则对音频样本进行节拍和调性估算；可手动修正本地缓存。标准 Camelot 同调、关系大小调、相邻调匹配。
4. 选择参考歌，同时可选择平稳、升速或跨风格策略、BPM 容差、半拍/双拍、跳过已播。推荐显示歌名、艺人、BPM、调性、风格和匹配分数；分数为规则排序，不代表成功概率。
5. 勾选“置顶浮窗”随时查看前四个候选。点击复制歌名或艺人+歌名，直接粘贴到 Serato 搜索框；双击主推荐列表复制歌名。切歌后手动确认，或尝试历史监听。
6. 演出模式阻止大型扫描，背景扫描支持取消。曲库缓存保存在 `~/Library/Application Support/SHADY DJ/Flow/library.json`，不写原音乐标签或 Serato 数据库。

### 可选离线 AI 曲风模型

默认分类基于元数据，不下载模型。可选使用 Audio Spectrogram Transformer (AudioSet，BSD-3-Clause) 预测无分类歌曲的广义风格，细分 DJ 曲风不保证准确。安装依赖和模型（首次需要下载）：

```bash
bash scripts/install.sh --ai
RUNTIME="$HOME/Library/Application Support/SHADY DJ/FlowRuntime"
"$RUNTIME/bin/huggingface-cli" download MIT/ast-finetuned-audioset-10-10-0.4593 --local-dir "$HOME/Music/shady-ast-model" --include '*.json' 'model.safetensors'
```

在 Flow 点击“选择 AI 模型”，选择下载目录，重新分析待确认歌曲。模型必须包含 safetensors 权重和配置，推理仅加载本地文件，禁用远程代码。模型和权重没有随项目分发。M1 8GB 建议演出前完成分析，AI 推理可能耗时；不在演出中加载模型。

## 兼容性 / 已知限制

- Serato 4.x 曲库适配以 `~/Library/Application Support/Serato/Library/master.sqlite` 为目标，动态检查 asset 字段；旧版 crate/Database V2 只做尽力读取。数据库仅用 SQLite read-only URI + query_only。外置盘、私有 schema 变化、音乐串流、受 DRM 保护文件不保证兼容。
- 自动播放参考是**实验性历史记录轮询**，2.5 秒检查一次；不是 Serato Deck 实时播放、推子或主输出状态。历史更新可能滞后，甚至不更新；手动选择始终可用。首次连接不把旧记录当成新播放。
- 未在真实 Mac / Serato 4.x / DJ 控制器上验证。浮窗在全屏 Space 及点击时焦点行为需实测；不保证不抢焦点。BPM 半倍频和调性估算可能出错；现场以你的耳朵与 Serato 为准。
- 中英文主要 UI 可切换，诊断/数据来源及少数提示可能混合显示。
- 本项目无 Serato 官方关联，不附带任何 Serato 软件或专有素材。请使用拥有授权的音乐及主题素材。

## 测试

```bash
cd Flow && python3 -m unittest discover -s tests -v && cd ..
swift test
bash scripts/build-app.sh
```

Python 测试覆盖 Camelot、推荐、排除已播、扫描、标签、缓存、只读 SQLite fixture、历史事件、旧 crate、音频估算及 FFmpeg 本地音频分析。保留原 XCTest。GitHub Actions 执行 macOS 构建和测试，完成后可下载产物；真机测试通过前勿用于正式演出。

MIT · 保留原 SHADY SKIN / SHADY DJ 版权、数据和提交历史。
