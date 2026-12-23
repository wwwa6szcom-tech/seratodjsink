# SHADY SKIN · 0.1.0

面向 macOS / Serato DJ Pro 4.x 的免费开源主题编辑器。默认简体中文，支持 English 切换。

**重要：本版是独立编辑器，并不是 Serato 原生换肤器。** 尚未找到经过验证的 Serato 4.x 第三方原生壁纸接口。应用内预览为 SHADY SKIN 原创视觉布局，不连接 Serato 音频或控制器，不是 Serato 的程序界面。本项目与 Serato 无官方关系。

[English README](README_EN.md) · [技术路线与检查清单](docs/ROADMAP.md)

## 首版功能

- 六个背景区域独立设置：整体、左 Deck、波形、右 Deck、Crates、音乐列表。
- 左右整张唱片图片独立设置，包含外圈和中心圆标。
- 每张图片独立调整透明度、缩放以及水平、垂直位置；清除单个区域。
- 强调色和唱片旋转模拟预览。
- 主题保存、导入、导出（单个 `.shadyskin` 文件，包含图片，不依赖原始图片路径）。
- 一键恢复 SHADY SKIN 默认主题；执行前自动备份当前主题，支持历史版本恢复。
- Serato DJ Pro 只读安装检测、版本确认和候选资源名称诊断，供后续验证。
- 无第三方库，无联网功能，无 Serato 程序修改、注入或签名变更。

## 在 Mac 上运行

需要 macOS 13+、Xcode 15+（Swift 5.9+）。下载并安装 Xcode 或对应工具链，然后打开终端，进入解压后的项目文件夹：

```bash
cd ~/Downloads/SHADY-SKIN
swift run SHADY-SKIN
```

也可用 Xcode 打开 `Package.swift`，选择 SHADY-SKIN scheme，然后点击运行。

打包为 macOS App：

```bash
./scripts/build-app.sh
open "dist/SHADY SKIN.app"
```

打包 DMG（可选）：

```bash
./scripts/build-dmg.sh
```

脚本在你的 Mac 上编译本机架构的应用，并仅对 SHADY SKIN 生成的 App 执行 ad-hoc 签名。生成物尚未经过 Apple 公证；不要关闭 macOS 安全保护。建议直接在本地从源码构建。macOS 13 兼容性是目标，尚需真机测试。

## 使用方法

1. 左侧选择主题编辑器，点击需要修改的背景区域或唱片卡片。
2. 在右侧选择图片，调节透明度、缩放和位置，检查预览。
3. 修改主题名称、强调色，点击保存；需要分享时点击导出。
4. 点击导入可读取朋友分享的 `.shadyskin` 文件（先备份当前主题）。
5. 点击备份与还原 → 一键还原默认主题。确认后，当前主题（包括有效的未保存草稿）先写入历史备份，再原子替换当前主题文件。
6. 在历史备份中选择日期和短 ID，点击恢复；恢复前同样备份当前主题。
7. 进入 Serato 检测，自动查找常见安装位置，或者手动选择 Serato DJ Pro.app。复制诊断报告，可用于下一阶段研究。报告只包含应用版本、标识及候选资源文件名/数量，不读取音乐或歌单。

图片由 macOS ImageIO 解码并统一转换为最长边不超过 1600 px 的 PNG。每个图片最多 8 MiB、累计最多 40 MiB；主题文件最多 56 MiB。导入时验证版本、参数、图片类型和尺寸。请只分享有授权的主题素材。

保存目录：

`~/Library/Application Support/SHADY SKIN/`

- `current.shadyskin`：当前已保存主题。
- `History/*.shadyskin`：自动备份。
- 备份不自动删除，用户可在 Finder 管理目录。删除前请自行备份。
- 如果当前磁盘文件损坏，软件报告错误，不会自动覆盖历史。请先手工备份整个目录，再联系维护者处理。
- 一键还原**不是 Serato 官方主题还原**；当前版本不修改 Serato，所以不存在 Serato 原生修改需要回滚。

## 测试与 GitHub

```bash
swift test
./scripts/build-app.sh
```

本项目附带 XCTest 测试以及 macOS GitHub Actions 构建工作流。源码交付环境没有 macOS/Swift 编译器；现有源码尚未由真实 Mac 编译、运行或验证。首次发布前务必运行测试、构建、真机 UI 检查。

在 GitHub 创建一个空的公开 `SHADY-SKIN` 仓库后，将本地项目推送：

```bash
git init -b main
git add .
git commit -m "Initial SHADY SKIN studio prototype"
git remote add origin https://github.com/YOUR_USERNAME/SHADY-SKIN.git
git push -u origin main
```

请将 YOUR_USERNAME 换成你的 GitHub 用户名。CI 首次成功后可从 Actions 获取构建产物；未经真机测试请勿标为稳定版。

## 许可证

MIT。Serato 名称与商标归各自权利人所有；本项目不附带 Serato 软件或任何提取的资源，也不附带未经许可的艺人照片或唱片图片。用户可自行导入有权使用的素材。
