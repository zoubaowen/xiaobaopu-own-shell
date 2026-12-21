#!/usr/bin/env python3
"""Package the GPL-3.0 corresponding source for the 小宝噗 desktop/mobile release.

Only source, build scripts, licenses and the checked-in upstream prebuilt core are
included. Local build outputs, private signing material, caches and temporary files
are excluded. Standard library only; works on Windows/Linux/macOS.

Usage (from repo root):
    python scripts/package_gpl_source.py [--output dist/xiaobaopu-gpl-source-<version>.zip]
"""

from __future__ import annotations

import argparse
import hashlib
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

ROOT_FILES = (
    "LICENSE",
    "README.md",
    "CONTRIBUTING.md",
    "DEVELOPMENT.md",
    "WINDOWS.md",
    "LINUX.md",
    "MACOS.md",
    "IOS.md",
    "IOS_MEDIA_SESSION.md",
    "NOVEL_PLUGINS.md",
    "pubspec.yaml",
    "pubspec.lock",
    "analysis_options.yaml",
    "package.json",
    "package-lock.json",
    ".metadata",
    ".editorconfig",
    ".gitignore",
    ".gitattributes",
)

SOURCE_DIRS = (
    "lib",
    "android",
    "ios",
    "macos",
    "windows",
    "linux",
    "native",
    "plugins",
    "assets",
    "scripts",
    "prebuilt",
    "docs",
    "packaging",
    "test",
    "integration_test",
    "test_driver",
    "third_party",
    "xiaobaopu_core",
    "own_shell",
)

# Directory names that are build outputs, caches or generated platform files.
EXCLUDED_DIRS = {
    "build",
    "dist",
    ".dart_tool",
    ".gradle",
    "target",
    ".memsearch",
    ".git",
    "node_modules",
    "ephemeral",
    ".cxx",
    "Pods",
    ".symlinks",
    "__pycache__",
    ".idea",
    ".vscode",
    ".tools",
    "jniLibs",
}

# Exact file names that may contain private signing material or local machine state.
EXCLUDED_FILES = {
    "keystore.properties",
    "key.properties",
    "local.properties",
    "device_pool.json",
    ".flutter-plugins",
    ".flutter-plugins-dependencies",
    ".env",
}

EXCLUDED_SUFFIXES = (
    ".jks",
    ".keystore",
    ".p12",
    ".pfx",
    ".pem",
    ".key",
    ".p8",
    ".mobileprovision",
    ".log",
    ".tmp",
    ".partial",
)

# These names must never appear in the published source archive.
FORBIDDEN_FRAGMENTS = (
    "keystore.properties",
    "key.properties",
    "/.env",
    "device_pool.json",
)
FORBIDDEN_SUFFIXES = (".jks", ".keystore", ".p12", ".pfx", ".pem", ".key", ".p8", ".mobileprovision")


def read_version() -> str:
    text = (ROOT / "pubspec.yaml").read_text(encoding="utf-8")
    match = re.search(r"^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+[0-9]+", text, re.MULTILINE)
    if not match:
        raise SystemExit("cannot read version from pubspec.yaml")
    return match.group(1)


def should_skip(path: Path) -> bool:
    rel = path.relative_to(ROOT)
    parts = rel.parts
    if parts and parts[0] == "dist":
        return True
    if any(part in EXCLUDED_DIRS for part in parts[:-1]):
        return True
    name = parts[-1]
    if name in EXCLUDED_FILES or name.startswith(".env."):
        return True
    if name.endswith(EXCLUDED_SUFFIXES):
        return True
    if name.startswith(".ptc-repl"):
        return True
    # Explicit secret-file patterns that could be named differently.
    if "keystore" in name.lower() and name.lower().endswith((".json", ".txt")):
        return True
    return False


def iter_files():
    for name in ROOT_FILES:
        path = ROOT / name
        if path.is_file() and not should_skip(path):
            yield path
    for directory in SOURCE_DIRS:
        base = ROOT / directory
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*")):
            if path.is_file() and not should_skip(path):
                yield path


def readme_text(version: str) -> str:
    return f"""小宝噗 {version} — GPL-3.0 对应源代码说明
================================================

本压缩包是小宝噗 v{version} 电脑/手机发行版对应的应用壳与自研核心源代码，
用于履行 GPL-3.0 的源代码提供义务。

包含内容：
- Flutter App 壳完整源码（lib/、各平台工程 android/ ios/ macos/ windows/ linux/）
- 构建脚本（scripts/、packaging/、native/、third_party/、plugins/）
- 小宝科技自研核心 xiaobaopu_core/（GPL-3.0-only，clean-room 实现）
- 许可证与第三方许可文件（LICENSE、assets/licenses/、安装包 licenses/）
- 随仓库分发的原作者预编译核心二进制 prebuilt/core/（仅作为构建输入，源码不在此仓库）

未包含（为安全与体积考虑）：
- 私有发布签名密钥、android/keystore.properties、*.jks / *.p12 等签名材料
- 本地构建产物（build/、dist/、target/、.dart_tool/、.gradle/ 等）
- 本机设备池/账号凭据（device_pool.json 等）

许可证：
- App 壳整体沿用 GPL-3.0（见 LICENSE）；修改与分发须遵守 GPL-3.0 并保留原作者版权声明。
- 自研核心 xiaobaopu_core 采用 GPL-3.0-only；源码见 xiaobaopu_core/。
- 原作者预编译核心二进制及第三方组件仍归各自权利人所有，许可文本随附。

构建：
- 见 DEVELOPMENT.md / WINDOWS.md 与 xiaobaopu_core/README.md。
- Windows 构建需要 Flutter 3.50.0、Visual Studio 2022 C++ 工作负载、Windows SDK。
- 可执行文件与安装器由源码构建得到，不是本源码包的一部分。

注意：本说明不是法律意见；正式分发前请由法务核对 GPL 义务与核心二进制授权。
"""


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", default="")
    args = parser.parse_args()
    version = read_version()
    output = Path(args.output) if args.output else ROOT / "dist" / f"xiaobaopu-gpl-source-{version}.zip"
    if not output.is_absolute():
        output = ROOT / output
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        output.unlink()

    files = list(iter_files())
    included_names: list[str] = []
    with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
        for path in files:
            rel = path.relative_to(ROOT).as_posix()
            lower = rel.lower()
            if any(fragment in lower for fragment in FORBIDDEN_FRAGMENTS) or lower.endswith(FORBIDDEN_SUFFIXES):
                raise SystemExit(f"refusing to include possible secret file: {rel}")
            archive.write(path, rel)
            included_names.append(rel)
        archive.writestr("GPL_SOURCE_README.txt", readme_text(version))

    digest = hashlib.sha256(output.read_bytes()).hexdigest()
    checksum_path = output.with_name(output.name + ".sha256")
    checksum_path.write_text(f"{digest}  {output.name}\n", encoding="utf-8")
    print(f"wrote {output} ({output.stat().st_size / (1024 * 1024):.1f} MiB, {len(included_names) + 1} files)")
    print(f"SHA256 {digest}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
