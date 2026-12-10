#!/bin/bash
# 用法：bash install_flutter_macos.sh [本地 Flutter SDK ZIP 的路径]
# 省略参数时，优先使用脚本旁的官方文件名，也能识别目录中唯一一个改过名的 ZIP。
set -euo pipefail

fail() {
  printf '安装未完成：%s\n' "$*" >&2
  exit 1
}

[[ "$(uname -s)" == Darwin ]] || fail "请在 Mac 的终端中运行。"
[[ $# -le 1 ]] || fail "只需传入一个 ZIP 文件，或省略参数以使用脚本所在目录。"

version=3.50.2
sdk_parent="$HOME/development"
sdk="$sdk_parent/flutter-$version"
case "$(uname -m)" in
  arm64) cpu=arm64 ;;
  x86_64)
    cpu=x86_64
    if [[ "$(sysctl -in sysctl.proc_translated 2>/dev/null)" == 1 ]]; then
      cpu=arm64
    fi
    ;;
  *) fail "无法识别这台 Mac 的处理器架构。" ;;
esac

# SHA-256 来自 Flutter 官方 macOS stable 发布清单。
if [[ "$cpu" == arm64 ]]; then
  filename="flutter_macos_arm64_${version}-stable.zip"
  expected=b68ccf5b6632f71ab0c8c7071e9e5017880933a311c164a51c7d03719f7d9578
else
  filename="flutter_macos_${version}-stable.zip"
  expected=8f88d13c530affd56b358f0ca81468e44c58c9ce74bfc5c1e691766a994227cb
fi
script_dir="$(CDPATH= cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
archive="${1:-$script_dir/$filename}"

case "${SHELL:-/bin/zsh}" in
  */zsh) profile="${ZDOTDIR:-$HOME}/.zprofile" ;;
  */bash)
    profile="$HOME/.bash_profile"
    for candidate in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
      if [[ -f "$candidate" ]]; then profile="$candidate"; break; fi
    done
    ;;
  *) fail "此脚本支持 macOS 的 zsh 和 bash，你的登录 shell 是 ${SHELL}。" ;;
esac

mkdir -p "$sdk_parent"
# 独占暂存目录，校验并解压成功后才将 SDK 移到最终位置。
stage="$sdk_parent/.install-flutter-$version"
mkdir "$stage" || fail "无法创建临时目录 ${stage}，请检查是否有另一份安装正在运行。"
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP INT TERM

if [[ -e "$sdk" || -L "$sdk" ]]; then
  dart_binary="$sdk/bin/cache/dart-sdk/bin/dart"
  [[ -x "$sdk/bin/flutter" && -x "$dart_binary" ]] ||
    fail "已有目录 $sdk 不像完整的 Flutter SDK，请检查后重试。"
  if [[ "$(cat "$sdk/version" 2>/dev/null)" != "$version" ]] &&
     [[ "$(plutil -extract frameworkVersion raw -o - "$sdk/bin/cache/flutter.version.json" 2>/dev/null)" != "$version" ]]; then
    fail "已有目录 $sdk 中的 Flutter 版本与 $version 不符，请检查后重试。"
  fi
  [[ "$(file -b "$dart_binary")" == *"$cpu"* ]] ||
    fail "已有目录 $sdk 中的 SDK 与本机芯片不匹配，请检查后重试。"
  printf '已找到 Flutter %s，复用现有安装。\n' "$version"
else
  if [[ $# -eq 0 && ! -e "$archive" ]]; then
    single_zip=''
    for candidate in "$script_dir"/*.[zZ][iI][pP]; do
      [[ -f "$candidate" ]] || continue
      [[ -z "$single_zip" ]] ||
        fail "在 ${script_dir} 找到多个 ZIP。请把 Flutter SDK 的 ZIP 路径作为脚本参数。"
      single_zip="$candidate"
    done
    archive="${single_zip:-$archive}"
  fi
  [[ -f "$archive" && -r "$archive" ]] ||
    fail "找不到可读的 ZIP：${archive}。请将 Flutter SDK 压缩包放在脚本旁，或把 ZIP 的实际路径作为脚本参数。"
  printf '正在校验 %s ...\n' "$archive"
  digest="$(shasum -a 256 < "$archive")"
  [[ "${digest%% *}" == "$expected" ]] ||
    fail "ZIP 校验失败。本机对应的官方文件是 ${filename}，请检查版本、芯片和下载是否完整。"
  printf '正在解压到 %s ...\n' "$sdk"
  ditto -x -k "$archive" "$stage"
  [[ -x "$stage/flutter/bin/flutter" && -x "$stage/flutter/bin/cache/dart-sdk/bin/dart" ]] ||
    fail "解压后缺少 Flutter 或 Dart 可执行文件。"
  mv "$stage/flutter" "$sdk"
fi

path_line="export PATH=\"\$HOME/development/flutter-${version}/bin:\$PATH\""
touch "$profile"
if ! grep -Fqx "$path_line" "$profile"; then
  printf '\n%s\n' "$path_line" >> "$profile"
fi
printf 'Flutter 已安装到 %s\nPATH 已配置到 %s\n' "$sdk" "$profile"
printf '新开终端即可使用。也可以在当前终端运行：\n%s\nflutter --version\n' "$path_line"
