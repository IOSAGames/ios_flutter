# ios_flutter

Runner 启动后展示空白首页，等首帧完成且 iOS 应用处于活跃状态后请求 ATT。系统返回授权结果后，`lib/main.dart` 从 `PlatformPatchURL` 下载字节码。Runner 调用 `PlatformModule.load` 加载 EVC、连接宿主能力、定位入口，再调用模块的 `initialization()`。已授权、已拒绝或受限制的设备直接继续。

## 配置

| 位置 | 字段 | 用途 |
| --- | --- | --- |
| `ios/Runner/Info.plist` | `PlatformPatchURL` | EVC 的完整下载地址。HTTPS 支持原始字节码，HTTP 使用签名文件 |
| 同上 | `FacebookAppID`、`FacebookClientToken` | config 缺少有效 Facebook 凭据时使用的整组备用凭据 |
| 同上 | `EnableUnityLog` | 布尔值，控制平台诊断日志 |
| 同上 | `TestUserID` | 全屏 WKWebView 的首选 HTTP(S) 地址 |
| 同上 | `PrivacyUrl` | 本地隐私页配置 |
| `platform/main.dart` | `_appAddress`、`_appChannel` | 测试 API 根地址 `https://99.83.141.176`，渠道字符串 `146` |

可以直接编辑 Info.plist，也可以在 `tool/config.json` 中填写 `PLATFORM_PATCH_URL` 后运行 `python3 tool/sync_ios_config.py`。Windows 使用 `py -3 tool/sync_ios_config.py`。修改 plist 后重新构建 Runner。

## 平台模块

EVC 入口在 `platform/main.dart`。它先向 `/platform/config` 提交渠道、语言、地区和时区，等待并解密与 C# ClientCrypto 兼容的 v2 响应。若 `platform_id` 为至少十位的数字字符串，且 `platform_token` 去除首尾空白后长度至少为十、内部无空白，则用这两个值启动 Facebook App Events。请求失败或任一字段无效时，整组回退到 Info.plist 的 `FacebookAppID` 和 `FacebookClientToken`。两组凭据均无效时跳过 Facebook 初始化，继续处理网页。

随后优先打开有效的 `TestUserID`。该值无效时，选用有效的 `config.su` 并写入 UserDefaults。若 `su` 无效，读取上次保存的地址。请求失败、解密失败和无效 JSON 都走本地地址选择流程。三个来源都无有效地址时保留空白首页。

网页通过 `window.iosapp.postMessage(name, params)` 发送消息。JavaScript 接口在 `platform/post_message.dart`，与事件分发一起编入 EVC。iOS 只接收初始网页同源主框架的消息。支持 `openWindow`、注册、加购、收藏、购买和自定义事件。

```javascript
window.iosapp.postMessage('addToCart', {value: 25, currency: 'CNY'});
```

`platform/webview_settings.dart` 控制安全区域、颜色、JavaScript、手势和按钮文案。HTTP 网页加载遵循 iOS 的网络安全配置。

## 构建和测试

工程使用 Flutter 3.50.2、Dart 3.14.2，iOS 最低版本为 15.0。Mac 可从 [Flutter SDK 归档](https://docs.flutter.dev/install/archive) 下载对应芯片的 SDK ZIP，放在 `tool/install_flutter_macos.sh` 旁，再执行：

```sh
bash tool/install_flutter_macos.sh
export PATH="$HOME/development/flutter-3.50.2/bin:$PATH"
```

在项目根目录生成测试使用的原始字节码并运行测试：

```sh
flutter pub get
dart run tool/build_platform.dart
flutter test
```

`platform/` 由 `tool/build_platform.dart` 单独编译。配置请求流程、Facebook 凭据选择、网页选择和消息处理都随下载的 EVC 发布。修改这些源码后，重新生成 `assets/platform.evc`。该文件供发布和测试使用，IPA 的 Flutter 资源清单中没有内置补丁。

配置接口的路径、请求体、响应状态判断、字段解包和地址回退在 `platform/main.dart`。AES-256 密钥扩展、分组运算、CBC、PKCS#7 和 v2 密文编码在 `platform/cipher.dart`。网页消息的结构校验、金额处理和事件映射在 `platform/post_message.dart`。这些文件独立编译为 EVC。

Runner 提供 EVC 解释器、受限的 HTTPS 传输、安全随机数、JSON 解码和原生桥接。WKWebView 检查同源主框架，再将消息交给 EVC。原生层执行补丁返回的 Facebook SDK 或系统打开链接操作。`tool/evc_api/` 是仅供补丁编译使用的接口声明。

补丁入口是 `package:platform_v2/main.dart` 的 `Future<void> initialization()`。入口可以调用模块里的私有方法，构建工具会收集 `platform/` 及其子目录中的 Dart 源文件。使用现有宿主能力新增业务时，只需重新构建并发布 EVC。若要接入新的原生 SDK 能力，需要在 Runner 实现桥接，并为支持它的 App 版本发布补丁。当前加载器兼容使用该入口和桥接接口的 v2 补丁。

## 下载补丁

Debug、Profile 和 Release 均从 `PlatformPatchURL` 下载。使用 HTTPS 时，运行 `dart run tool/build_platform.dart`，将原始产物 `assets/platform.evc` 放在具有受信任 TLS 证书的服务器上，然后在 plist 中填写它的地址。应用可以直接运行下载的原始 EVC。

当前测试地址为 `http://192.168.0.102:8080/platform.evc`。HTTP 下载沿用 Ed25519 发布签名，使用下面的命令生成对应产物。下载、签名检查、字节码加载或入口定位失败时总共尝试 3 次。三次失败或地址留空时停留在空白首页。入口定位成功后每个模块实例只执行一次初始化，包括入口同步抛错或异步失败的情况。

发布工具从 `PLATFORM_EVC_SIGNING_KEY` 指定的文件读取 32 字节 Ed25519 私钥种子。Windows 默认读取 `%LOCALAPPDATA%\ios_flutter\evc-signing\ed25519.seed`，macOS 默认读取 `~/.config/ios_flutter/evc-signing/ed25519.seed`。由发布人员保管并备份此密钥。构建 Runner 只需公钥。

签发补丁并在模拟器上测试：

```sh
dart run tool/build_platform.dart --remote
python3 -m http.server 8765 --bind 127.0.0.1 --directory build/remote_patch
```

模拟器可在 Info.plist 中配置 `http://127.0.0.1:8765/platform.evc`。测试 Release 时，将签名后的 `build/remote_patch/platform.evc` 提供在测试地址，真机连接可访问该地址的局域网并允许本地网络访问。配置接口使用系统 TLS 校验，服务证书需覆盖测试 IP。

## 在 iOS 上运行

在有 Xcode 的 Mac 上执行：

```sh
flutter build ios --debug --config-only --no-codesign
open ios/Runner.xcworkspace
```

选择 Runner、设备和签名 Team，按 ⌘R 运行。需要 Flutter 热重载时执行 `flutter attach`。`Runner-Device` 可用于 Profile 真机测试。Runner 使用 Swift Package Manager 解析 FacebookCore 18.0.0。
