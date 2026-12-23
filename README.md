# DJ NB · 一款牛逼惨的助手 · Next Alpha

为 macOS / Serato DJ Pro 用户开发的免费、开源、本地优先 DJ 工作台，默认简体中文、支持英文。MIT。
本分支为待构建并待实机验收的开发版本，不是已经发布的正式演出工具。

[English](README_EN.md) · [验收清单](docs/NEXT_BUILD_ACCEPTANCE.md) · [AI 原理及限制](docs/AI_CONTENT_RECOMMENDATION.md)

## SKIN · 原生换肤（仅已准备布局）

用户已授权的实机测试，在已具备外部图片引用的 Serato DJ Pro 4.0.0 环境中，替换一张独立生成的 PNG 后，直接正常打开 Serato 本体确实显示新壁纸；原图成功按哈希恢复，安装包主程序及主要资源未改变。

- 新的原生页面检测已准备布局，选择整体背景，备份后应用，正常重新启动 Serato 查看；支持还原本工具首次修改前的原图片。
- 共用唱盘图片是实验功能，仍需验证实机效果。独立左右唱盘、各区域独立原生替换及顶端标识更改尚未验证；工作室中的独立分区预览不等于原生效果。
- 此适配器不初始化新安装或修改任何 QML 缓存、Serato 应用本体、登录、曲库、音频和播放功能。未准备布局、未知版本或检测不到实际外部图片引用时禁用应用。请选择有授权的自定义图片。
- 应用或还原前完全退出 Serato 和布局准备工具。备份、校验、回滚只针对确认的外部图像。还原不会撤销第三方准备的布局，也不是 Serato 出厂设置。
- 原本的独立主题工作室、左右唱盘预览、区域图片编辑、导入/导出、历史备份保留，和原生换肤页面独立。

## FLOW · 本地音频智能推荐

- 音乐文件与 Serato 曲库只读，优先使用已存在的 BPM/调性，补充本地音频分析。支持半拍/双拍、Tempo 容差、Camelot 调性及能量匹配。
- 完整版可用本地 Audio Spectrogram Transformer 提取音频表征，按音频内容相似性重排符合条件的下一首歌曲。无需播放过或曾经选择。AI 不可用时明确显示规则推荐，不伪装成 AI。
- 首次深度分析可以增量进行、保存缓存；曲库较大时应在非演出时分批分析。
- 演出窗口可切换紧凑浮窗/展开推荐，一键复制到 Serato 搜索。真实全屏 Spaces、焦点行为和自动 Deck 识别仍待真机验证；历史监听为实验功能，手动参考曲始终可用。
- 不上传音频；不会控制播放、改变 Cue、节拍网格、文件或数据库。

## Apple Silicon DMG

完整 AI 版须通过 Codemagic 指定构建的全部检查，确认 `DJ-NB-arm64-full.dmg` 和 SHA-256 文件后才能下载。安装时拖入 Applications，不需要安装 Xcode、Homebrew、Python 或 FFmpeg。构建环境锁定 macOS 26.1，目的是修复之前 macOS 27 构建的 Python 在 26.1 无法启动；更早 macOS 的兼容性仍待确认。安装包使用 ad-hoc 签名，未经过 Apple 公证，不应关闭系统安全保护。真机验收前不要用于正式演出。

## 开发与测试

```sh
cd Flow && python3 -m unittest discover -s tests -v && cd ..
swift test
bash scripts/build-dmg.sh full
```

开发者在 macOS 构建，需兼容的 Swift、Python 3.12 + Tk 等依赖；打包脚本生成独立的完整运行环境和本地模型。项目不附带 Serato 软件或第三方换肤工具的专有代码与素材。与 Serato 无官方关联。
