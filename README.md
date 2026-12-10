# ios_flutter

iOS Runner 首帧显示空白首页。ATT 授权流程返回后，Runner 从 Info.plist 的 `PlatformPatchURL` 下载并加载 EVC 字节码，再调用模块的 `initialization`。Debug、Profile、Release 使用相同的启动路径。下载或加载失败最多尝试三次。业务入口只执行一次。首次启动无网络且下载失败时，应用停留在首页。

## 宿主和平台模块

| 位置 | 职责 |
| --- | --- |
| `lib/main.dart`、`lib/src/evc/` | 下载并验证模块，用 dart_eval 运行字节码，传递启动数据和原生调用 |
| `ios/Runner/` | 系统 ATT、Facebook SDK 初始化和事件上报、WKWebView 展示、注入脚本和同源主框架消息转发。启动时一次性提供设备信息、配置和专用数据目录 |
| `platform/main.dart`、`platform/cipher.dart`、`platform/web_address.dart` | 请求配置、v2 信封加解密、日志脱敏、FB 凭据选择、网页地址选择及专用目录内的缓存读写 |
| `platform/webview_settings.dart`、`platform/post_message.dart` | WebView 外观、注入页面的 API、消息校验和 FB 事件映射 |

平台模块向 `http://99.83.141.176/api/platform/config` 提交渠道、语言、地区和时区。v2 协议使用随机 IV、AES-256-CBC 和 PKCS#7 填充，与原服务端兼容。模块优先使用配置返回的整组 FB 凭据，失败时使用 Info.plist 的备用值。网页地址按 `TestUserID`、远程 `su`、本地缓存的顺序选择，并兼容旧版保存在 UserDefaults 中的地址。

网页可用以下方式发送事件。事件名和参数的处理均在模块内。

```javascript
window.iosapp.postMessage('addToCart', { value: 25, currency: 'CNY' });
```

## 配置

| 位置 | 字段 | 用途 |
| --- | --- | --- |
| `ios/Runner/Info.plist` | `PlatformPatchURL` | 模块完整地址，当前配置为 `http://192.168.0.102:8080/platform.evc` |
| 同上 | `FacebookAppID`、`FacebookClientToken` | Facebook 备用凭据 |
| 同上 | `EnableDebugLog` | 控制启动、配置请求和 Facebook 调试日志。在 Xcode 控制台筛选 `[platform]` |
| 同上 | `TestUserID`、`PrivacyUrl` | 优先网页地址、本地隐私页配置 |
| `tool/config.json` | `AppAddress`、`AppChannel` | API 根地址和渠道字符串，同步到 `platform/main.dart` 的 `_appAddress`、`_appChannel` |

编辑 `tool/config.json` 后，在 Windows 或 Mac 的项目根目录运行以下命令。工具会同步 Info.plist 中的 FB 配置和补丁地址，把 API 根地址和渠道写入平台源码，并重新编译 EVC。

```sh
flutter pub get
dart run tool/sync_ios_config.dart
```

`AppAddress` 填写 HTTP(S) API 根地址，例如 `http://99.83.141.176/api`。模块会追加 `/platform/config`。`AppChannel` 填字符串，例如 `"146"`。本项目的补丁下载和配置请求使用 Dart 的 `HttpClient`，支持直接访问 HTTP IP 地址。更换 API 地址或渠道后，发布新 EVC 即可生效。更换 `PlatformPatchURL` 后需要重新构建 Runner。真机访问局域网 IP 需要本地网络权限和可达的服务器。

WKWebView 加载的网页和子资源遵循 iOS 的 ATS 策略。网页使用 HTTPS 可兼容项目支持的 iOS 版本。[Apple 的 ATS 说明](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsallowslocalnetworking)

## 构建与分发平台模块

项目使用 Flutter 3.50.2、Dart 3.14.2，iOS 部署目标为 15.0。模块构建器和宿主均锁定 dart_eval 1.0.1。Mac 可将对应芯片的 Flutter SDK ZIP 放在 `tool/install_flutter_macos.sh` 旁，执行 `bash tool/install_flutter_macos.sh`，并将 `$HOME/development/flutter-3.50.2/bin` 加入 PATH。

Windows 上如果终端默认使用旧版 SDK，可在 PowerShell 中选择项目版本。其他安装位置请替换第一行路径。

```powershell
$env:Path = "D:\ProgramData\FlutterSDK\3.50.2\flutter\bin;$env:Path"
flutter --version
```

同步工具根据 `PLATFORM_PATCH_URL` 的协议生成发布文件。HTTP 自动生成原始和签名 EVC。HTTPS 或留空时默认生成原始 EVC，如需同时生成签名文件，运行 `dart run tool/sync_ios_config.dart --remote`。命令完成后，将对应的文件上传到补丁地址。

| 分发方式 | 应发布的文件 |
| --- | --- |
| HTTP，包括当前局域网地址 | `build/remote_patch/platform.evc`，含 Ed25519 签名 |
| 受信任的 HTTPS | 原始文件 `build/platform/platform.evc` 或同版本的签名文件 |

只需要原始 EVC 时运行 `dart run tool/build_platform.dart`。签名工具从 `PLATFORM_PATCH_SIGNING_KEY` 指向的文件读取 32 字节 Ed25519 种子，兼容变量 `PLATFORM_EVC_SIGNING_KEY`。默认位置为 Windows 的 `%LOCALAPPDATA%/ios_flutter/evc-signing/ed25519.seed` 或 macOS 的 `~/.config/ios_flutter/evc-signing/ed25519.seed`。

本地模拟器测试可运行 `python3 -m http.server 8765 --bind 127.0.0.1 --directory build/remote_patch`，再将模块地址配置为 `http://127.0.0.1:8765/platform.evc`。迁移时需为新 Runner 部署匹配的 EVC。仍在使用旧 Runner 的客户端继续使用原有模块地址。

## 验证与构建 IPA

```sh
flutter test
flutter analyze
```

`platform/` 独立于宿主的 Dart 入口，模块构建产物位于 `build/`。Xcode 构建在 Flutter 嵌入框架后检查实际的 Runner.app，发现误加入的模块资源会报告路径并终止构建。

在安装 Xcode 的 Mac 上，用项目的 Flutter SDK 生成 Runner 配置。Xcode 的构建脚本从 `ios/Flutter/Generated.xcconfig` 读取 `FLUTTER_ROOT`。切换 SDK 后需要重新生成这份配置，否则 Swift 可能找不到 `FlutterImplicitEngineDelegate`、`FlutterImplicitEngineBridge` 和 `FlutterSceneDelegate`。

```sh
flutter --version
flutter precache --ios
flutter pub get
flutter build ios --debug --config-only --no-codesign
sdk=$(sed -n 's/^FLUTTER_ROOT=//p' ios/Flutter/Generated.xcconfig)
"$sdk/bin/flutter" --version
open ios/Runner.xcworkspace
```

如果升级后 Xcode 日志提示 `FlutterAppDelegate.h` 已变化且 `Runner-primary-Bridging-header.pch` 需要重建，在 Xcode 选择 **Product → Clean Build Folder** 后重新构建 Runner。在 Runner target 选择签名 Team，即可运行真机 Debug。构建 Release IPA 时在同一终端运行 `flutter build ipa --release`。
