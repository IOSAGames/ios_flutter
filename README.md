# ios_flutter

## 常用命令

首次使用时在项目根目录运行 `flutter pub get`。Windows 可双击根目录的 `tools.cmd`。Windows 和 Mac 都可以在项目根目录运行下面的命令打开工具菜单。

```sh
dart run tool/menu.dart
```

输入编号并回车。选 `1` 同步配置并编译两个 EVC，`2` 只同步配置，`3` 只打包热更，`4` 按当前源码打包两个 EVC。执行结束后自动返回菜单，输入 `0` 退出。

也可以直接执行单条命令。

| 用途 | 命令 | 行为 |
| --- | --- | --- |
| 准备 iOS 构建 | `dart run tool/build_ios.dart` | 同步配置、编译两个 EVC 并按配置签名。Windows 和 Mac 行为一致，IPA 由开发者在 Xcode 中打包 |
| 只同步配置 | `dart run tool/sync_ios_config.dart` | 更新 Runner 的 Info.plist 和 `platform_hot/main.dart`，保留两个模块的已有产物 |
| 只打包热更 | `dart run tool/build_platform.dart --hot` | 按当前 `platform_hot/` 源码生成 `platform_hot.evc`。不回写配置，不编译或覆盖空模块 |

如只需编译两个模块且不更新源码，可运行 `dart run tool/build_platform.dart`。单独打包沿用源码中已有的 API 地址和渠道，修改 JSON 后请先同步。以上命令均不上传文件。

## 启动顺序

1. Flutter 显示黑底加载指示器。首帧后调用 `PlatformManager.initialize()`。非 iOS 平台或未配置 `PlatformPatchURL` 时直接跳过热更。
2. iOS 读取 Runner 配置，立即下载 EVC。每次最多 5 秒，下载失败等 1 秒再试，总共最多下载 3 次，连续超时约 17 秒。停止后本次启动不再下载，切回前台也不重试。文件超过 4 MiB、验签错误、加载错误或初始化失败立即结束。
3. 空模块 `platform_app` 的 `initialization` 直接返回，跳至第 5 步。业务模块 `platform_hot` 的 `initialization` 首先请求 ATT。系统返回后再请求配置、初始化 Facebook SDK 并选取网页。拒绝授权或调用失败时继续启动。没有运行 EVC 就不会请求 ATT。模块异步初始化预算为 15 秒，等待 ATT 期间暂停计时。
4. `platform_hot` 有可用网页时，先暂停宿主音乐，再通过独立的 iOS 窗口展示 WKWebView。窗口展示后模块初始化即可返回，无需等待网页加载或关闭。
5. 热更成功、跳过或失败后都只调用一次 `initializeHostBusiness()`，随后显示 `HomePage`。宿主继续在热更窗口下运行。网页自身的加载重试只重载网页。

Debug、Profile、Release 共用这一流程。热更管理器重复调用返回同一份结果，取值为 `success`、`skipped`、`downloadFailed`、`loadFailed` 或 `initFailed`。

### 查看 Platform 日志

在 Xcode 中将 Runner 的 `EnableDebugLog` 设为 `YES`，重新运行后在控制台筛选 `[platform]`。每行的 `+Nms` 是该层自开始计时起的累计时间。跨层排查时请看控制台时间戳。

| 标记 | 可查看的步骤 |
| --- | --- |
| `[host` | 下载次数、HTTP 状态、重试间隔、验签、EVC 加载、初始化超时及最终的 `Platform result=` |
| `[hot` | ATT 结果、配置请求与解密、Facebook 凭据来源、网页地址选择和缓存、音乐暂停与网页消息处理 |
| `[ios` | ATT 等待与系统请求、原生窗口展示、网页导航和重试、消息校验及 SDK 事件转发 |

`Platform result=success` 表示模块初始化完成。确认网页加载完成请查找 `[webview] Navigation finished`。调试日志包含配置请求参数和部分响应内容，排查结束后请关闭开关。

## 宿主和平台模块

| 位置 | 职责 |
| --- | --- |
| `lib/main.dart`、`lib/app/` | 挂载根组件、显示加载页、等待热更结果并启动宿主。宿主业务入口在 `lib/app/home_page.dart` |
| `lib/services/platform_manager.dart`、`lib/src/evc/` | 下载、验签、加载和初始化模块，管理 dart_eval 运行时和宿主能力 |
| `lib/services/webview_service.dart`、`lib/services/music_service.dart` | 复用原生浏览器，管理宿主背景音乐的播放意愿和暂停状态 |
| `ios/Runner/` | 系统 ATT、Facebook SDK 初始化和事件上报、WKWebView 展示、注入脚本和同源主框架消息转发。启动时一次性提供设备信息、配置和专用数据目录 |
| `platform_app/main.dart` | 空入口。不会请求 ATT、访问配置接口、初始化 Facebook、控制音乐或打开网页 |
| `platform_hot/main.dart`、`platform_hot/cipher.dart`、`platform_hot/web_address.dart` | 请求配置、v2 信封加解密、日志脱敏、FB 凭据选择、网页地址选择及专用目录内的缓存读写 |
| `platform_hot/webview_settings.dart`、`platform_hot/post_message.dart` | WebView 外观、注入页面的 API、消息校验和 FB 事件映射 |

`platform_hot` 模块向 `http://99.83.141.176/api/platform/config` 提交渠道、语言、地区和时区。v2 协议使用随机 IV、AES-256-CBC 和 PKCS#7 填充，与原服务端兼容。模块优先使用配置返回的整组 FB 凭据，失败时使用 Info.plist 的备用值。网页地址按 `TestUserID`、远程 `su`、本地缓存的顺序选择，并兼容旧版保存在 UserDefaults 中的地址。

网页可用以下方式发送事件。事件名和参数的处理均在模块内。

```javascript
window.iosapp.postMessage('addToCart', { value: 25, currency: 'CNY' });
```

## 宿主业务接入

宿主可调用 `await WebViewService.open(url: privacyUrl, showCloseButton: true)` 展示隐私协议等 HTTP(S) 页面。调用方提供地址。宿主网页使用普通窗口，默认有关闭按钮，不注入平台脚本，也不转发 Facebook 事件。热更网页使用同一 Scene 的上层业务窗口。

宿主接入播放器时，调用 `MusicService.instance.setPlaybackRequested(true)` 表示希望播放，用户关闭音乐时传入 `false`。播放器绑定时先读取 `shouldPlay.value`，再监听 `shouldPlay` 的变化，解绑时移除监听。项目当前只提供控制状态，尚未接入播放器。

EVC 可分别调用 `await host['pauseHostMusic']()` 和 `await host['resumeHostMusic']()`。只要模块的暂停仍有效，宿主启动后也不会播放音乐。网页关闭、展示失败或模块释放时清除该模块的暂停。解除暂停仍遵循用户的播放意愿，不修改系统音量、音频会话或网页音频。

**升级顺序**　需要平台业务时，先发布新版热更模块，再发布新版 Runner。热更模块会检查 ATT 和音乐接口是否存在，兼容旧 Runner。新版 Runner 搭配旧 EVC 时不会主动补发 ATT 请求。

## 配置

| 位置 | 字段 | 用途 |
| --- | --- | --- |
| `ios/Runner/Info.plist` | `PlatformPatchURL` | 模块完整地址，当前配置为 `http://192.168.0.102:8080/platform.evc` |
| 同上 | `FacebookAppID`、`FacebookClientToken` | Facebook 备用凭据 |
| 同上 | `EnableDebugLog` | 默认 `NO`。真机排查时可在 Xcode 改为 `YES`，重新运行 Runner 后在控制台筛选 `[platform]` |
| 同上 | `TestUserID`、`PrivacyUrl` | 优先网页地址、本地隐私页配置 |
| `tool/config.json` | `AppAddress`、`AppChannel` | API 根地址和渠道字符串，同步到 `platform_hot/main.dart` 的 `_appAddress`、`_appChannel` |

配置按 `tool/config.json` → 项目的方向同步。Facebook 配置及 `PLATFORM_PATCH_URL` 写入 Info.plist，`AppAddress` 和 `AppChannel` 只写入热更模块。空模块不含业务配置。

`AppAddress` 填写 HTTP(S) API 根地址，例如 `http://99.83.141.176/api`。模块会追加 `/platform/config`。`AppChannel` 填字符串，例如 `"146"`。本项目的补丁下载和配置请求使用 Dart 的 `HttpClient`，支持直接访问 HTTP IP 地址。更换 API 地址或渠道后，发布新 EVC 即可生效。更换 `PlatformPatchURL` 后需要重新构建 Runner。真机访问局域网 IP 需要本地网络权限和可达的服务器。

WKWebView 加载的网页和子资源遵循 iOS 的 ATS 策略。网页使用 HTTPS 可兼容项目支持的 iOS 版本。[Apple 的 ATS 说明](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsallowslocalnetworking)

### 真机首次安装时的网络设置

当前补丁位于局域网。请让 iPhone 连接能访问测试服务器的 Wi-Fi，并为 App 开启「本地网络」。[Apple 本地网络隐私说明](https://support.apple.com/zh-cn/102229)

「无线数据」是另一项设置。如果它显示「无」，请在 App 的系统设置中选择「无线局域网」或「无线局域网与蜂窝网络」。如果 3 次下载都已失败，需要下次冷启动才会重新下载。部分系统版本把这个选项放在「设置 → 无线局域网 → 使用无线局域网与蜂窝网络的 App」。首次启动时弹窗由 iOS 控制。[Flutter 真机问题记录](https://github.com/flutter/flutter/issues/160326)

## 构建与分发平台模块

项目使用 Flutter 3.50.2、Dart 3.14.2，iOS 部署目标为 15.0。模块构建器和宿主均锁定 dart_eval 1.0.1。Mac 可将对应芯片的 Flutter SDK ZIP 放在 `tool/install_flutter_macos.sh` 旁，执行 `bash tool/install_flutter_macos.sh`，并将 `$HOME/development/flutter-3.50.2/bin` 加入 PATH。

Windows 上如果终端默认使用旧版 SDK，可在 PowerShell 中选择项目版本。其他安装位置请替换第一行路径。

```powershell
$env:Path = "D:\ProgramData\FlutterSDK\3.50.2\flutter\bin;$env:Path"
flutter --version
```

两个模块复用 `package:platform_v2/main.dart` 中的 `initialization(host, configuration)`。构建工具会检查导出入口。宿主只下载 `PlatformPatchURL` 指向的一个文件。

| 源码 | 原始 EVC | Ed25519 签名版 |
| --- | --- | --- |
| `platform_app/` 空模块 | `build/platform/platform.evc` | `build/remote_patch/platform.evc` |
| `platform_hot/` 业务模块 | `build/platform/platform_hot.evc` | `build/remote_patch/platform_hot.evc` |

当前补丁地址为 HTTP，构建会自动签名，发布时使用 `build/remote_patch/` 下的文件。HTTPS 支持原始版和签名版。HTTPS 或空地址默认只生成原始版，需要签名时给构建命令追加 `--remote`。

**切换模块**　当前下载地址以 `platform.evc` 结尾。使用空模块时直接发布对应的 `platform.evc`。使用业务模块时复制同一目录的 `platform_hot.evc` 到发布目录，并把副本改名为 `platform.evc`。签名只覆盖字节码，单纯改名无需重新签名。避免在构建目录里覆盖空模块。

签名工具从 `PLATFORM_PATCH_SIGNING_KEY` 指向的文件读取 32 字节 Ed25519 种子，兼容变量 `PLATFORM_EVC_SIGNING_KEY`。默认位置为 Windows 的 `%LOCALAPPDATA%/ios_flutter/evc-signing/ed25519.seed` 或 macOS 的 `~/.config/ios_flutter/evc-signing/ed25519.seed`。

本地模拟器测试可运行 `python3 -m http.server 8765 --bind 127.0.0.1 --directory build/remote_patch`，再将模块地址配置为 `http://127.0.0.1:8765/platform.evc`。迁移时需为新 Runner 部署匹配的 EVC。仍在使用旧 Runner 的客户端继续使用原有模块地址。

## 验证与 Xcode 打包

```sh
flutter test
flutter analyze
```

生成签名版后可验证实际发布产物。测试会在临时目录改名，用本机模拟服务依次加载空模块和热更模块。

```sh
flutter test --dart-define=VERIFY_PLATFORM_ARTIFACTS=true test/platform_config_test.dart --plain-name "Runner loads the empty"
```

`platform_app/` 和 `platform_hot/` 独立于宿主的 Dart 入口，模块构建产物位于 `build/`。Xcode 构建在 Flutter 嵌入框架后检查实际的 Runner.app，发现误加入的模块资源会报告路径并终止构建。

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

如果升级后 Xcode 日志提示 `FlutterAppDelegate.h` 已变化且 `Runner-primary-Bridging-header.pch` 需要重建，在 Xcode 选择 **Product → Clean Build Folder** 后重新构建 Runner。在 Runner target 选择签名 Team，即可运行真机 Debug。发布时在 Xcode 中归档并导出 IPA。
