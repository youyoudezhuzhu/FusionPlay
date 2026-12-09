# Android APK 体积优化

## 1.4.1 的 31.8 MB 从哪来

检查 release APK（未压缩总大小约 68 MB）：

| 内容 | 未压缩大小 |
|---|---:|
| 3 份 `libflutter.so`（arm64-v8a / armeabi-v7a / x86_64） | 31.7 MB |
| 3 份 `libapp.so`（Dart AOT） | 13.4 MB |
| 3 份 `libfusionplay_core.so`（Rust） | 10.3 MB |
| 3 份 `libc++_shared.so` | 3.4 MB |
| `MiSansVF.ttf` 变量字体 | 4.5 MB |
| dex / 资源 / 其他 | 约 4 MB |

APK 里的 native 库已被 deflate 压缩（`useLegacyPackaging = true`），但“三个 CPU 架构各带一套 Flutter engine + Rust core”占了绝大部分。功能并不多，体积主要来自通用 APK 的多架构重复。

## 2. 本版优化

1. **Release 出 32/64 位通用 APK**（`FUSIONPLAY_ABIS=armeabi-v7a,arm64-v8a`，CI 用 `--target-platform android-arm,android-arm64`）。
   - 相对三架构通用包只去掉 x86_64 一套 Flutter/Rust/C++ 库；32 位和 64 位设备共用同一个安装包和在线更新清单。
   - 体积约为 arm64 单包的两倍（两套 native 库），仍显著低于原先的三架构包。
   - 这是体积最大的单一优化项。
2. **字体子集化**：MiSans 从 4.3 MB 全量变量字体裁剪为 `MiSansUI.ttf`（约 2.1 MB，保留 4121 个字形：UI 固定文案 + GB2312 一级常用汉字 + ASCII）。动态歌曲名/歌词里的生僻字由 Android 系统字体 fallback 渲染，避免全量 CJK 字体占用。
3. **移除未使用的 `media3-exoplayer-hls` 依赖**（应用只使用 ExoPlayer 播放网络音频/普通媒体，不构建 HLS source）。
4. **限定资源语言**：`resourceConfigurations = ["zh","en"]`，避免打包无关翻译资源。
5. 保留现有 R8 minify/shrinkResources、Rust `opt-level=s` + fat LTO + strip、native 压缩、Dart `--obfuscate --split-debug-info`。

## 3. 兼容性与后续

- Release 同时包含 **armeabi-v7a 和 arm64-v8a**，32 位和 64 位设备下载同一个 APK、走同一份在线更新清单，不需要额外分发。
- x86_64 只在本地调试构建中保留（`-Abis all`），不进入发布包，也不需要更新协议按 ABI 拆分。
- 字体子集对固定 UI 文案保持 MiSans 字形；极端生僻字/部分歌词字符会落到系统 fallback，属于体积与字体完整性的取舍。

## 4. 验证方式

实际构建后可用：

```bash
unzip -l FusionPlay-Android-*.apk | sort -k1 -nr | head
```

确认不再出现 `lib/x86_64/`、`lib/armeabi-v7a/`，且 `assets/fonts/MiSansUI.ttf` 约 2 MB；最终大小以 CI 产物为准。
