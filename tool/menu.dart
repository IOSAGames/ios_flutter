import 'dart:io';

import 'build_ios.dart' as ios;
import 'build_platform.dart' as platform;
import 'sync_ios_config.dart' as config;

Future<void> main() async {
  final tools = <String, ({String label, Future<void> Function() run})>{
    '1': (label: '准备 iOS 构建（同步配置并编译两个 EVC）', run: () => ios.main([])),
    '2': (label: '只同步 config.json 到项目', run: () => config.main([])),
    '3': (
      label: '只打包热更模块 platform_hot.evc',
      run: () => platform.main(['--hot']),
    ),
    '4': (label: '按当前源码打包两个 EVC（不同步配置）', run: () => platform.main([])),
  };

  while (true) {
    stdout.writeln('\n=== iOS 构建工具 ===');
    for (final entry in tools.entries) {
      stdout.writeln('  ${entry.key}. ${entry.value.label}');
    }
    stdout.writeln('  0. 退出');
    stdout.write('请输入编号并按回车 > ');
    await stdout.flush();
    final choice = stdin.readLineSync()?.trim();
    if (choice == null || choice == '0' || choice.toLowerCase() == 'q') return;
    final tool = tools[choice];
    if (tool == null) {
      stderr.writeln('编号无效，请重新选择。');
      continue;
    }

    stdout.writeln('\n正在执行：${tool.label}');
    // The existing CLI entrypoints report failures through the process exit code.
    exitCode = 0;
    await tool.run();
    if (exitCode == 0) {
      stdout.writeln('执行完成。');
    } else {
      stderr.writeln('执行失败（退出码 $exitCode），请重新选择。');
    }
  }
}
