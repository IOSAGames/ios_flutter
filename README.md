# ios_flutter

iOS Runner 首帧显示空白 HomePage，等待 ATT 返回后，从 Info.plist 的 `PlatformPatchURL` 下载 QuickJS 补丁。加载器解析补丁内的 ES 模块，调用 `main.js` 唯一的公开入口 `initialization(host)`。Debug、Profile 和 Release 共用这条启动路径。下载或加载失败最多尝试三次；入口一旦开始执行，即使失败也不会重复初始化。

## 配置

| 位置 | 字段 | 用途 |
| --- | --- | --- |
| `ios/Runner/Info.plist` | `PlatformPatchURL` | 完整补丁地址，当前为 `http://192.168.0.102:8080/platform.qjs` |
| 同上 | `FacebookAppID`、`FacebookClientToken` | 服务端凭据无效时使用的整组备用凭据 |
| 同上 | `EnableDebugLog` | 布尔值，当前测试配置为 YES。Xcode 控制台筛选 `[platform]` 可查看 config 请求、返回体和 Facebook SDK 初始化日志，Debug 和 Release 都读取此开关 |
| 同上 | `TestUserID` | 首选全屏网页地址 |
| 同上 | `PrivacyUrl` | 本地隐私页配置 |
| `platform/main.js` | `appAddress`、`appChannel` | 测试 API 根地址 `http://99.83.141.176`，渠道字符串 `146` |

也可以编辑 `tool/config.json` 并运行 `python3 tool/sync_ios_config.py` 同步 plist。Windows 使用 `py -3 tool/sync_ios_config.py`。修改 Info.plist 后需要重新构建 Runner。

## 热更模块

`platform/main.js` 按 `appAddress` 的 HTTP 或 HTTPS 协议向 `/platform/config` 提交渠道、语言、地区和时区。Runner 的 Info.plist 已为 HTTP 测试主机 `99.83.141.176` 配置 ATS 例外。`platform/cipher.js` 实现与 C# ClientCrypto 兼容的 v2 信封，在补丁内使用 AES-256-CBC、随机 IV、PKCS#7 和 Base64 编码。AES 实现来自 aes-js 4.0.0-beta.5，MIT 许可随补丁发布。

`initialization` 等待 config 结果，校验 `platform_id` 和 `platform_token`。远程凭据有效时初始化 Facebook SDK，任一字段无效或请求失败时回退到 plist 中的整组凭据。两组均无效时继续处理网页。网页按 `TestUserID`、`config.su`、本地缓存的顺序选择。选中 `config.su` 时写入 UserDefaults。所有地址均无效时保留空白首页。

`platform/webview_settings.js` 配置全屏样式，`platform/post_message.js` 定义注入网页的 API、事件映射和参数校验。WKWebView 将同源主框架的消息交给仍在运行的 QuickJS 模块，Runner 执行模块返回的原生操作。

```javascript
window.iosapp.postMessage('addToCart', { value: 25, currency: 'CNY' });
```

`lib/src/quickjs/` 提供解释器、补丁内的模块解析、HTTP 和 HTTPS 传输、系统随机数和 iOS 桥接。业务模块可以相对路径导入同一补丁中的文件。新增宿主原生能力需要随 Runner 发版，使用已有能力的业务变更只需重新发布补丁。

## 生成与发布

工程使用 Flutter 3.50.2、Dart 3.14.2，iOS 部署目标为 15.0。Mac 可以将对应芯片的 Flutter SDK ZIP 放在 `tool/install_flutter_macos.sh` 旁，运行 `bash tool/install_flutter_macos.sh` 并将 `$HOME/development/flutter-3.50.2/bin` 加入 PATH。

如果打包时提示 `highest supported language version is 3.7`，先在当前终端选择项目的 SDK。Windows PowerShell 使用下列命令，其他安装位置请替换第一行中的路径。

```powershell
$env:Path = "D:\ProgramData\FlutterSDK\3.50.2\flutter\bin;$env:Path"
dart --version
```

在 Mac 上运行 `flutter doctor -v` 查看当前 SDK 的版本和安装路径。如果用 `flutter upgrade` 原地升级，安装目录会保留原名称。确认 `flutter --version` 显示 Flutter 3.50.2 和 Dart 3.14.2 后，在同一终端运行 `flutter pub get` 和 `dart run tool/build_platform.dart` 即可生成 `assets/platform.qjs`。

```sh
flutter pub get
dart run tool/build_platform.dart --remote
```

| 分发方式 | 放到服务器上的文件 |
| --- | --- |
| 当前局域网 HTTP 测试地址 | `build/remote_patch/platform.qjs`，附带 Ed25519 发布签名 |
| 受信任 HTTPS | `assets/platform.qjs`，由 `dart run tool/build_platform.dart` 生成，也可以使用签名产物 |

`platform.qjs` 是包含版本标记和 UTF-8 ES 模块源码的单文件包。构建工具递归收集 `platform/` 下的 `.js` 文件。`platform/` 及补丁产物均未声明为 Flutter assets。迁移时，新 Runner 和新补丁应配套分发；仍在使用旧 Runner 的客户端需要原有 `.evc` 地址。

发布工具从 `PLATFORM_PATCH_SIGNING_KEY` 指向的文件读取 32 字节 Ed25519 私钥种子，兼容已有 `PLATFORM_EVC_SIGNING_KEY`。默认使用 Windows 的 `%LOCALAPPDATA%\ios_flutter\evc-signing\ed25519.seed` 或 macOS 的 `~/.config/ios_flutter/evc-signing/ed25519.seed`。模拟器本地测试可用 `python3 -m http.server 8765 --bind 127.0.0.1 --directory build/remote_patch` 提供签名文件，再将 plist 地址改为 `http://127.0.0.1:8765/platform.qjs`。

## 验证与构建 IPA

Flutter 测试在桌面进程中执行真实 QuickJS，需要将 `LIBQUICKJSC_TEST_PATH` 设为与测试进程架构匹配的动态库的绝对路径。以下为默认 pub 缓存在 macOS 上的示例。

```sh
export LIBQUICKJSC_TEST_PATH="${PUB_CACHE:-$HOME/.pub-cache}/hosted/pub.dev/quickjs_engine-0.1.7/macos/Frameworks/libquickjs_c_bridge_plugin.dylib"
flutter test
flutter analyze
```

在 Windows 上安装 CMake 与 Visual Studio C++ 工具链后，使用 PowerShell 从同一版本的插件源码生成测试 DLL。

```powershell
$package = Join-Path "$env:LOCALAPPDATA/Pub/Cache/hosted/pub.dev" "quickjs_engine-0.1.7"
cmake -S "$package/native" -B build/quickjs-native -G "Visual Studio 17 2022" -A x64
cmake --build build/quickjs-native --config Release
$env:LIBQUICKJSC_TEST_PATH = (Resolve-Path build/quickjs-native/Release/quickjs_c_bridge_plugin.dll).Path
flutter test
```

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

Runner 通过 Swift Package Manager 集成 FacebookCore 和 QuickJS 原生引擎。真机使用局域网测试地址时，需要能访问补丁服务器并允许本地网络访问。config 服务的 TLS 证书需要覆盖配置的主机地址。
