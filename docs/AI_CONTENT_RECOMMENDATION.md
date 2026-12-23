# DJ NB FLOW: 离线音频内容推荐（第一阶段）

## 使用方式
1. 安装完整 AI 版（基础版不包含神经网络权重）。
2. 在 FLOW 导入 Serato 曲库或扫描本地曲目。此时不需要播放历史。
3. 点 **AI 深度分析**（也可先选择本地 AST 模型），对已有曲库中的歌曲提取音频特征。大曲库可能需要数小时，请在演出前分批完成。分析可以停止，已完成的缓存保留；再次分析时跳过未变化且已使用同一模型索引的曲目。
4. 选择一首参考曲目。开启 **AI 音频匹配** 可使用音频相似度参与排序；关闭则恢复原有规则排序。
5. 候选结果的 AI / 规则列及详情如实区分是否具有可比较音频特征。音频相似度是余弦值，不是衔接成功概率；已知 BPM 的硬性容差仍保留。
6. 演出浮窗默认为紧凑版（参考曲 + 一条下一首 + 复制），可以展开查看四首候选。应用不控制音频播放或自动切换歌曲。

## Audio model and limitations
- The existing bundled Audio Spectrogram Transformer (AST) AudioSet classifier is used locally to extract learned audio representations from two bounded 10-second excerpts, not just genre labels or playback history. Genre tags and manual corrections are retained. The new ranking combines timbre/content similarity with existing BPM/key/genre/energy rules. A known incompatible tempo is still excluded.
- Audio vectors are normalized/quantized to signed 8-bit and cached separately inside the existing schema-1 JSON; a 768-value feature takes about 1 KB base64 per track. Older readers can still read their original track entries but may discard the optional AI cache on saving. Actual model weight/configuration bytes are fingerprinted, so two incompatible vectors cannot be compared. No audio, history or library data is sent over the network.
- An unknown or incompatible feature vector falls back deterministically to rules, explicitly labeled. Model errors do not erase existing metadata. Playback history is not a scoring input; the existing optional skip-played filter remains.
- This is an initial content model, not a trained DJ-specific transition/phrase-alignment system. It does not guarantee precise beatgrid, vocal collision avoidance, harmonic correctness or mix quality. No real-library recommendation benchmark has been performed yet.
- The Tk overlay is topmost and compact/expandable. Cross-Space/Serato full-screen stacking and focus behavior require separate macOS verification; no assurance that Tk's topmost attribute alone works above a full-screen Serato window.

## Validation
The deterministic tests in `Flow/tests/test_content_ai.py` cover quantization, model identity, cache compatibility, audio reranking, no-history recommendations, known-BPM gating, metadata preservation, mock AST forward integration, and mock GUI/overlay behavior. The full installer smoke test (`Flow/main.py --self-test --with-ai`) additionally demands a usable embedding from the real bundled model. A real packaged macOS build and performance validation remain necessary.
