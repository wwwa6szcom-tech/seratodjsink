# 技术路线与真机验收

## 当前边界

Serato 官方公开的 Library + Display、Display Modes、Crates 4.0 文档没有描述完整第三方皮肤/壁纸导入接口。
- https://support.serato.com/hc/en-us/articles/223364427-Library-Display
- https://support.serato.com/hc/en-us/articles/225122768-Display-Modes
- https://support.serato.com/hc/en-us/articles/227561407-Crates-in-Serato-DJ-Pro-Serato-DJ-Lite-4-0

外观编辑、持久化、主题分享、恢复是本版实现。原生应用必须单独验证，不应将只读检测结果或编辑器预览误称为应用成功。

## 第一版验收清单

- [ ] 在 Apple Silicon Mac 上执行 swift test；全部通过。
- [ ] 在 macOS 13+ 通过 Xcode/构建脚本启动 App；测试系统版本与 CPU 架构。
- [ ] 上传六张不同背景图，确认每个对应区域显示并能独立调节。
- [ ] 上传两张不同完整唱片，确认图像各自显示、旋转模拟不影响音乐。
- [ ] 保存、退出、重启，确认名字、图片、各项参数一致。
- [ ] 导出后清除主题，导入同一文件，确认所有素材保留；测试校验损坏文件。
- [ ] 未保存时还原默认，恢复历史记录，验证未保存的有效草稿未丢失。
- [ ] 检查 Serato 安装文件、歌单、Cue 与音频设置未被程序访问或修改。
- [ ] 中文与英语切换检查；窄窗口和 Retina 检查。
- [ ] 运行 Serato 4.x 版本检测；候选名称不是经确认的皮肤资源映射。
- [ ] 建立公开 GitHub 仓库并运行 CI；仅在验证之后发布可下载的正式版本。

## 未来原生集成的准入要求

1. 用户提供实际 Serato 4.x 版本及本软件的只读诊断报告。
2. 确认是否存在官方或明确授权的主题资源接口、格式和版本兼容矩阵。
3. 只在证实接口的前提下实现版本专用适配器；不得以跳过平台安全、破坏程序签名、替换未知程序组件作为默认方案。
4. 任何允许的适配器应进行预检查、备份原始目标文件、合法性验证、事务写入及崩溃恢复；必须有独立的恢复测试。
5. 在独立测试环境验证音频/控制器/库数据完整性后，再考虑发布；无接口则保持本项目独立编辑器定位。

## 数据格式

`.shadyskin` v1 = 单个 UTF-8 JSON 文档，带 schemaVersion、name、accentHex、artwork、rotateVinyl。artwork 键固定对应八个区域（见 Region 枚举），每项含 image（Base64 PNG）、opacity、zoom、x、y。文件内没有路径或执行内容。
