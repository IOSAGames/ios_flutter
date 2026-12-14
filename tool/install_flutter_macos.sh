#!/bin/bash
# Usage: bash install_flutter_macos.sh [path to a local Flutter SDK ZIP]
# Without a path, look next to this script for the official filename or a single renamed ZIP.
set -euo pipefail

fail() {
  printf 'Installation failed (%s)\n' "$*" >&2
  exit 1
}

[[ "$(uname -s)" == Darwin ]] || fail "Run this script in Terminal on a Mac."
[[ $# -le 1 ]] || fail "Pass one ZIP file or omit the argument to search the script directory."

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
  *) fail "Could not identify the CPU architecture of this Mac." ;;
esac

# SHA-256 checksums come from the official Flutter stable release manifest for macOS.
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
  *) fail "This script supports zsh and bash on macOS. Your login shell is ${SHELL}." ;;
esac

mkdir -p "$sdk_parent"
# Use an exclusive staging directory. Move the SDK into place only after verification and extraction succeed.
stage="$sdk_parent/.install-flutter-$version"
mkdir "$stage" || fail "Could not create ${stage}. Check whether another installation is running."
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP INT TERM

if [[ -e "$sdk" || -L "$sdk" ]]; then
  dart_binary="$sdk/bin/cache/dart-sdk/bin/dart"
  [[ -x "$sdk/bin/flutter" && -x "$dart_binary" ]] ||
    fail "The existing Flutter SDK in $sdk appears incomplete. Check the directory and try again."
  if [[ "$(cat "$sdk/version" 2>/dev/null)" != "$version" ]] &&
     [[ "$(plutil -extract frameworkVersion raw -o - "$sdk/bin/cache/flutter.version.json" 2>/dev/null)" != "$version" ]]; then
    fail "The Flutter version in $sdk does not match $version. Check the installation and try again."
  fi
  [[ "$(file -b "$dart_binary")" == *"$cpu"* ]] ||
    fail "The SDK in $sdk is incompatible with this CPU. Check the installation and try again."
  printf 'Reusing the existing Flutter %s installation.\n' "$version"
else
  if [[ $# -eq 0 && ! -e "$archive" ]]; then
    single_zip=''
    for candidate in "$script_dir"/*.[zZ][iI][pP]; do
      [[ -f "$candidate" ]] || continue
      [[ -z "$single_zip" ]] ||
        fail "Found multiple ZIP files in ${script_dir}. Pass the path to the Flutter SDK ZIP as an argument."
      single_zip="$candidate"
    done
    archive="${single_zip:-$archive}"
  fi
  [[ -f "$archive" && -r "$archive" ]] ||
    fail "Cannot read ${archive}. Place the Flutter SDK ZIP next to this script or pass its path as an argument."
  printf 'Verifying %s ...\n' "$archive"
  digest="$(shasum -a 256 < "$archive")"
  [[ "${digest%% *}" == "$expected" ]] ||
    fail "ZIP checksum mismatch. Expected ${filename} for this Mac. Check the SDK version, CPU architecture and download integrity."
  printf 'Extracting to %s ...\n' "$sdk"
  ditto -x -k "$archive" "$stage"
  [[ -x "$stage/flutter/bin/flutter" && -x "$stage/flutter/bin/cache/dart-sdk/bin/dart" ]] ||
    fail "The Flutter or Dart executable is missing after extraction."
  mv "$stage/flutter" "$sdk"
fi

path_line="export PATH=\"\$HOME/development/flutter-${version}/bin:\$PATH\""
touch "$profile"
if ! grep -Fqx "$path_line" "$profile"; then
  printf '\n%s\n' "$path_line" >> "$profile"
fi
printf 'Installed Flutter in %s\nUpdated PATH in %s\n' "$sdk" "$profile"
printf 'Open a new terminal or run the following commands in this one.\n%s\nflutter --version\n' "$path_line"
