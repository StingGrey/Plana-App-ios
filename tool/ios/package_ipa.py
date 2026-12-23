#!/usr/bin/env python3
"""在仓库根目录执行 python3 tool/ios/package_ipa.py，打包并校验未签名 IPA。"""

import os
from pathlib import Path
import shutil
import stat
import subprocess
from tempfile import TemporaryDirectory
from zipfile import ZIP_DEFLATED, ZIP_STORED, BadZipFile, ZipFile


def verify(app: Path, ipa: Path) -> None:
    """与编译产物直接比较，不解包、不跟随符号链接。"""
    paths = {"Payload/": None, "Payload/Runner.app/": app}
    for path in app.rglob("*"):
        name = "Payload/Runner.app/" + path.relative_to(app).as_posix()
        if not path.is_symlink() and path.is_dir():
            name += "/"
        paths[name] = path

    with ZipFile(ipa) as archive:
        if len(archive.infolist()) != len(paths) or set(archive.namelist()) != paths.keys():
            raise BadZipFile("IPA 文件清单与 Runner.app 不符")
        for entry in archive.infolist():
            name = entry.filename
            if entry.compress_type not in (ZIP_STORED, ZIP_DEFLATED):
                raise BadZipFile(f"不是标准 ZIP 存储或 Deflate 压缩: {name}")
            path = paths[name]
            packed = entry.external_attr >> 16
            if path is None:
                if packed != (stat.S_IFDIR | 0o755):
                    raise BadZipFile("Payload 目录权限不符")
                continue
            mode = path.lstat().st_mode
            if stat.S_IFMT(mode) != stat.S_IFMT(packed):
                raise BadZipFile(f"文件类型改变: {name}")
            if stat.S_ISLNK(mode):
                expected = os.fsencode(os.readlink(path))
            else:
                if stat.S_IMODE(mode) != stat.S_IMODE(packed):
                    raise BadZipFile(f"文件权限改变: {name}")
                expected = b"" if entry.is_dir() else path.read_bytes()
            if archive.read(entry) != expected:
                raise BadZipFile(f"文件内容改变: {name}")


def package(app: Path, output: Path) -> None:
    if not (app / "Runner").is_file() or not os.access(app / "Runner", os.X_OK):
        raise ValueError(f"缺少可执行的 Runner: {app}")
    output.parent.mkdir(parents=True, exist_ok=True)
    # 每次只打包这次的产物，不让压缩工具更新已有的 ZIP、残留旧版文件。
    with TemporaryDirectory(dir=output.parent) as tmp:
        payload = Path(tmp) / "Payload"
        payload.mkdir()
        payload.chmod(0o755)  # 外层目录权限不随打包机的 umask 改变
        shutil.copytree(app, payload / "Runner.app", symlinks=True, copy_function=shutil.copy)
        archive = Path(tmp) / "app.ipa"
        seven = shutil.which("7zz") or shutil.which("7z") or shutil.which("7za")
        if seven:
            try:
                subprocess.run(
                    [seven, "a", "-tzip", "-mm=Deflate", "-mx=9", "-mtc=off",
                     "-mmt=3", "-snl", "-bd", archive.name, "Payload"],
                    cwd=tmp, check=True,
                )
                verify(app, archive)
            except (subprocess.CalledProcessError, BadZipFile) as error:
                print(f"7-Zip 打包未通过，改用系统 zip: {error}", flush=True)
                seven = None
        if not seven:
            archive = Path(tmp) / "fallback.ipa"
            subprocess.run(
                ["zip", "-q", "-9", "-X", "-y", "-r", archive.name, "Payload"],
                cwd=tmp, check=True,
            )
            verify(app, archive)
        archive.replace(output)
    print(f"已校验 {output} ({output.stat().st_size:,} bytes)")


if __name__ == "__main__":
    package(Path("build/ios/iphoneos/Runner.app"), Path("build/ios/Plana-App-unsigned.ipa"))
