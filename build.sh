#!/bin/bash
# 秒搜 MiaoFind —— 一键构建脚本
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="$ROOT/src"
BUILD="$ROOT/build"
APP="$BUILD/MiaoFind.app"
CONTENTS="$APP/Contents"
SIGN_IDENTITY="MiaoFind Local Signing"

echo "==> 清理"
rm -rf "$BUILD"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"

echo "==> 编译 Swift 源码"
swiftc \
  -O -whole-module-optimization \
  -parse-as-library \
  -target arm64-apple-macos13.0 \
  -framework SwiftUI -framework AppKit -framework Carbon \
  -framework QuickLookThumbnailing -framework AVFoundation \
  "$SRC"/*.swift \
  -o "$CONTENTS/MacOS/MiaoFind"

echo "==> 写入 Info.plist"
cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>           <string>MiaoFind</string>
    <key>CFBundleDisplayName</key>    <string>秒搜</string>
    <key>CFBundleExecutable</key>     <string>MiaoFind</string>
    <key>CFBundleIdentifier</key>     <string>com.niufox.miaofind</string>
    <key>CFBundleVersion</key>        <string>1.0</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundlePackageType</key>    <string>APPL</string>
    <key>CFBundleIconFile</key>       <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key> <string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key>       <string>NSApplication</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSDocumentsFolderUsageDescription</key><string>秒搜仅在本机读取文稿文件夹的文件名与目录结构以建立本地搜索索引，不会读取或上传文件内容。</string>
    <key>NSDesktopFolderUsageDescription</key><string>秒搜仅在本机读取桌面的文件名与目录结构以建立本地搜索索引，不会读取或上传文件内容。</string>
    <key>NSDownloadsFolderUsageDescription</key><string>秒搜仅在本机读取下载文件夹的文件名与目录结构以建立本地搜索索引，不会读取或上传文件内容。</string>
    <key>NSRemovableVolumesUsageDescription</key><string>秒搜仅在本机读取外接磁盘的文件名与目录结构以建立本地搜索索引，不会读取或上传文件内容。</string>
    <key>NSNetworkVolumesUsageDescription</key><string>秒搜仅在本机读取网络卷宗的文件名与目录结构以建立本地搜索索引，不会读取或上传文件内容。</string>
    <key>NSAppleMusicUsageDescription</key><string>当你主动选择收录音乐资料库目录时，秒搜仅读取其中的文件名与目录结构用于本机索引，不访问 Apple Music 服务、不上传任何信息。</string>
    <key>NSPhotoLibraryUsageDescription</key><string>秒搜不调用照片框架读取照片内容；仅当你主动开启照片图库目录的文件名索引时，按文件夹访问授权读取文件名与目录结构，且默认整体跳过照片图库。</string>
</dict>
</plist>
PLIST

if [ -f "$ROOT/AppIcon.icns" ]; then
  cp "$ROOT/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"
fi

echo "==> 写入英/俄本地化 InfoPlist"
# 系统弹窗（文件夹授权、照片/音乐库等）与程序坞名称跟随系统语言，中文为默认
mkdir -p "$CONTENTS/Resources/en.lproj" "$CONTENTS/Resources/ru.lproj"
cat > "$CONTENTS/Resources/en.lproj/InfoPlist.strings" <<'EN'
CFBundleDisplayName = "MiaoFind";
NSDocumentsFolderUsageDescription = "MiaoFind reads file names and folder structure in Documents on this Mac only, to build a local search index. It never reads or uploads file contents.";
NSDesktopFolderUsageDescription = "MiaoFind reads file names and folder structure on the Desktop on this Mac only, to build a local search index. It never reads or uploads file contents.";
NSDownloadsFolderUsageDescription = "MiaoFind reads file names and folder structure in Downloads on this Mac only, to build a local search index. It never reads or uploads file contents.";
NSRemovableVolumesUsageDescription = "MiaoFind reads file names and folder structure on external disks on this Mac only, to build a local search index. It never reads or uploads file contents.";
NSNetworkVolumesUsageDescription = "MiaoFind reads file names and folder structure on network volumes on this Mac only, to build a local search index. It never reads or uploads file contents.";
NSAppleMusicUsageDescription = "When you choose to index the Music library, MiaoFind only reads file names and folder structure for a local index. It does not use Apple Music services and uploads nothing.";
NSPhotoLibraryUsageDescription = "MiaoFind does not use the Photos framework to read photo content. Only if you enable file-name indexing for the Photos library does it read file names and folder structure with folder access, and the library is skipped by default.";
EN
cat > "$CONTENTS/Resources/ru.lproj/InfoPlist.strings" <<'RU'
CFBundleDisplayName = "MiaoFind";
NSDocumentsFolderUsageDescription = "MiaoFind читает имена файлов и структуру папок в «Документах» только на этом Mac, чтобы построить локальный индекс поиска. Содержимое файлов не читается и не загружается.";
NSDesktopFolderUsageDescription = "MiaoFind читает имена файлов и структуру папок на «Рабочем столе» только на этом Mac, чтобы построить локальный индекс поиска. Содержимое файлов не читается и не загружается.";
NSDownloadsFolderUsageDescription = "MiaoFind читает имена файлов и структуру папок в «Загрузках» только на этом Mac, чтобы построить локальный индекс поиска. Содержимое файлов не читается и не загружается.";
NSRemovableVolumesUsageDescription = "MiaoFind читает имена файлов и структуру папок на внешних дисках только на этом Mac, чтобы построить локальный индекс поиска. Содержимое файлов не читается и не загружается.";
NSNetworkVolumesUsageDescription = "MiaoFind читает имена файлов и структуру папок на сетевых томах только на этом Mac, чтобы построить локальный индекс поиска. Содержимое файлов не читается и не загружается.";
NSAppleMusicUsageDescription = "Если вы включите индексацию медиатеки «Музыка», MiaoFind прочитает только имена файлов и структуру папок для локального индекса. Сервисы Apple Music не используются, ничего не загружается.";
NSPhotoLibraryUsageDescription = "MiaoFind не использует Photos framework для чтения содержимого фото. Только при включении индексации имён файлов медиатеки «Фото» он читает имена файлов и структуру папок в рамках доступа к папке; по умолчанию медиатека пропускается.";
RU

echo "==> 代码签名"
# 优先使用稳定的本地自签证书：指定要求（DR）由证书叶子决定，覆盖安装后
# TCC 授权（桌面/文稿/下载/完全磁盘访问等）可跨构建保留，不会因 cdhash 变化反复弹窗。
# 证书不存在时回退 ad-hoc：能正常运行，但每次二进制变化都会改变指定要求，授权可能需要重新授予。
if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"${SIGN_IDENTITY}\""; then
  codesign --force --deep --sign "${SIGN_IDENTITY}" "$APP" >/dev/null 2>&1
  echo "    已使用稳定证书「${SIGN_IDENTITY}」签名"
else
  codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
  echo "    ⚠️ 未找到「${SIGN_IDENTITY}」，已使用临时 ad-hoc 签名。"
  echo "       覆盖安装后系统授权可能无法保留；运行一次 scripts/create-signing-cert.sh 可修复。"
fi

echo "==> 完成: $APP"
