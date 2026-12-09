# ios_flutter

iOS 宿主提供 `openWebView(url, settings)` 和 Facebook App Events。首页按钮执行随包平台模块中的 `openFullScreenWebView()`。

网页地址和 WebView 设置集中在 `platform/webview_settings.dart`。默认打开百度，全屏显示在安全区内，背景纯黑。这里可以调整展示方式、颜色（RGB）、状态栏、JavaScript、网页前进后退手势和按钮文案。`closeButtonTitle` 留空表示禁止关闭，`retryButtonTitle` 留空表示禁用重试按钮。应用的竖屏方向由 iOS 工程统一声明。

## 构建 platform

在项目根目录运行以下命令。修改 `platform/` 后重新生成字节码，并将源码与 `assets/platform.evc` 一起提交。

```sh
flutter pub get
dart run tool/build_platform.dart
flutter test
```

## 在 iOS 上运行

用 Xcode 做真机测试时，打开 `ios/Runner.xcworkspace`，在顶部选择 `Runner-Device` 和已连接的 iPhone 或 iPad，按 ⌘R。这个 Scheme 的 Run 操作使用 Profile，Dart 代码在构建时预编译。需要 Flutter 热重载时，选择 `Runner` 和 iOS 模拟器。

在有 Xcode 的 Mac 上，用 `flutter devices` 查看设备 ID，将它赋给 `IOS_DEVICE_ID`，并在当前 shell 中设置测试或生产环境的两个 Facebook 配置值。Runner 通过 Swift Package Manager 解析 FacebookCore 18.0.0。

```sh
flutter run --profile -d "$IOS_DEVICE_ID" \
  --dart-define="FACEBOOK_APP_ID=$FACEBOOK_APP_ID" \
  --dart-define="FACEBOOK_CLIENT_TOKEN=$FACEBOOK_CLIENT_TOKEN"
```

测试与生产构建分别传入对应 Meta 应用的值。省略这两个参数也能打开网页。构建脚本将这两个客户端配置同步到 Runner 的 Info.plist，SDK 的自动事件记录已关闭。

业务代码可在持有宿主 `PlatformRuntime` 实例的位置显式调用 `await platform.logFacebookEvent('example_event', {'screen': 'home'})`。事件参数支持字符串和数值。使用测试应用配置时，可在 Meta Events Manager 中核对该事件。首页按钮只调用 WebView。

## iOS 验收

在 Xcode 中打开 `ios/Runner.xcworkspace`，选择 Runner 并在 iPhone、iPad 模拟器上运行测试。启动应用后点击首页按钮，确认百度页面铺满安全区、外围为黑色，转动设备保持竖屏，侧滑和下拉均无法关闭页面。离线启动网页应显示「重试」，恢复网络后点击可重新加载。

