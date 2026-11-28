#!/bin/bash
# 构建并打包成 .app + .dmg(无需 Xcode,仅 SwiftPM)。
set -e
cd "$(dirname "$0")"

VERSION="$(sed -nE 's/.*releaseTag = "v([^"]+)".*/\1/p' Sources/Tokei/AppVersion.swift | head -n 1)"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "无法从 AppVersion.swift 读取版本号" >&2
    exit 1
fi

LOCAL_BUILD="${TOKEI_LOCAL_BUILD:-0}"
if [[ "$LOCAL_BUILD" != 0 && "$LOCAL_BUILD" != 1 ]]; then
    echo "TOKEI_LOCAL_BUILD must be 0 or 1." >&2
    exit 1
fi
RELEASE_SIGNER="179DB3FE8B760ECE94A5EBB3D559C2E26C66B022"
IDENTITY_ARGS=()
if [ -n "${TOKEI_CODESIGN_KEYCHAIN:-}" ]; then
    IDENTITY_ARGS=("$TOKEI_CODESIGN_KEYCHAIN")
fi
if [ "${TOKEI_CODESIGN_IDENTITY+x}" = x ]; then
    CODESIGN_IDENTITY="$TOKEI_CODESIGN_IDENTITY"
else
    # Omit -v so security includes the self-signed release identity.
    CODESIGN_IDENTITY="$(security find-identity -p codesigning "${IDENTITY_ARGS[@]}" |
        sed -nE 's/^[[:space:]]*[0-9]+\) ([0-9A-F]+) "Meterly Release".*/\1/p' |
        awk -v pin="$RELEASE_SIGNER" '$0 == pin { print; exit }')"
    CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
fi
if [ "$LOCAL_BUILD" = 0 ]; then
    case "$CODESIGN_IDENTITY" in
        "Meterly Release"|"$RELEASE_SIGNER"|179db3fe8b760ece94a5ebb3d559c2e26c66b022)
            # Use the fingerprint so a different certificate with the same name cannot sign a release.
            CODESIGN_IDENTITY="$RELEASE_SIGNER"
            ;;
        *)
            echo "Release builds require the pinned Meterly Release identity." >&2
            exit 1
            ;;
    esac
fi

# 只记录本次打包日期，不把它混入正式版本号或 CFBundleVersion。
# 允许测试和可复现打包显式指定日期。
BUILD_DATE="${TOKEI_BUILD_DATE:-$(date '+%Y.%m.%d')}"
if [[ ! "$BUILD_DATE" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}$ ]]; then
    echo "构建日期格式无效，应为 YYYY.MM.DD: $BUILD_DATE" >&2
    exit 1
fi

# Command Line Tools 27 的 SwiftUI SDK 会引用 SwiftUIMacros.StateMacro，
# 但部分 CLT 安装并未包含对应插件。此时使用同一工具链自带的 26.x SDK。
if [[ -z "${SDKROOT:-}" ]]; then
    DEVELOPER_PATH="$(xcode-select -p 2>/dev/null || true)"
    DEFAULT_SDK="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
    SWIFTUI_CORE_MODULES="$DEFAULT_SDK/System/Library/Frameworks/SwiftUICore.framework/Versions/A/Modules"
    SWIFTUI_MACROS_PLUGIN="$DEVELOPER_PATH/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib"

    if [[ "$DEVELOPER_PATH" == */CommandLineTools ]] \
        && [[ -d "$SWIFTUI_CORE_MODULES" ]] \
        && grep -Rqs 'type: "StateMacro"' "$SWIFTUI_CORE_MODULES" \
        && [[ ! -f "$SWIFTUI_MACROS_PLUGIN" ]]; then
        COMPATIBLE_SDK="$DEVELOPER_PATH/SDKs/MacOSX26.sdk"
        if [[ ! -d "$COMPATIBLE_SDK" ]]; then
            echo "当前 Command Line Tools 缺少 SwiftUIMacros，请安装完整 Xcode 后重试" >&2
            exit 1
        fi
        export SDKROOT="$COMPATIBLE_SDK"
        echo "Command Line Tools 缺少 SwiftUIMacros，使用兼容 SDK: $SDKROOT"
    fi
fi

# 通用二进制：Apple 芯片和 Intel 各编一份再用 lipo 合成（issue #13）。
# 不走 `--arch arm64 --arch x86_64`：那条路要完整 Xcode 的 xcbuild，
# 只装 Command Line Tools 的机器编不了。本地只想快点验证时可设 TOKEI_ARCHS=arm64。
ARCHS="${TOKEI_ARCHS:-arm64 x86_64}"
BUILD_JOBS="${TOKEI_BUILD_JOBS:-2}"
[[ "$BUILD_JOBS" =~ ^[1-9][0-9]*$ ]] || { echo "TOKEI_BUILD_JOBS 必须是正整数" >&2; exit 1; }
for arch in $ARCHS; do
    case "$arch" in
        arm64|x86_64) ;;
        *) echo "TOKEI_ARCHS 只支持 arm64 / x86_64: $arch" >&2; exit 1 ;;
    esac
    # Keep slices separate because SwiftPM can report the same output path for both architectures.
    swift build -c release --arch "$arch" --scratch-path ".build/package-$arch" --jobs "$BUILD_JOBS"
done

APP="Meterly.app"
PROJ_DIR="$(dirname "$(pwd)")"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# 二进制
merge_arches() {
    local product="$1" output="$2" slices=() arch
    for arch in $ARCHS; do
        slices+=("$(swift build -c release --arch "$arch" --scratch-path ".build/package-$arch" --show-bin-path)/$product")
    done
    lipo -create "${slices[@]}" -output "$output"
    for arch in $ARCHS; do
        lipo "$output" -verify_arch "$arch" || { echo "$product 缺少 $arch" >&2; exit 1; }
    done
}
merge_arches Tokei "$APP/Contents/MacOS/Tokei"
chmod 755 "$APP/Contents/MacOS/Tokei"

# 打包 Python 脚本和配置到 Resources
cp "$PROJ_DIR/usage.30s.py" "$APP/Contents/Resources/"
[ -f "$PROJ_DIR/pricing.json" ] && cp "$PROJ_DIR/pricing.json" "$APP/Contents/Resources/"
[ -f "$PROJ_DIR/pricing_overrides.json" ] && cp "$PROJ_DIR/pricing_overrides.json" "$APP/Contents/Resources/"
[ -f "AppIcon.icns" ] && cp "AppIcon.icns" "$APP/Contents/Resources/"
[ -d "Sources/Tokei/Resources/sit" ] && cp -R "Sources/Tokei/Resources/sit" "$APP/Contents/Resources/"
# 界面词表：中文是源语言（代码里的原文就是 key），其他语言各一份 <lang>.lproj
for lproj in Localization/*.lproj; do
    [ -d "$lproj" ] && cp -R "$lproj" "$APP/Contents/Resources/"
done

# Info.plist
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Meterly</string>
    <key>CFBundleDisplayName</key><string>Meterly</string>
    <key>CFBundleIdentifier</key><string>com.tokei.app</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    $(if [ "$LOCAL_BUILD" = 1 ]; then echo '<key>TokeiLocalBuild</key><true/>'; fi)
    <key>TokeiBuildDate</key><string>${BUILD_DATE}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleExecutable</key><string>Tokei</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
    <key>CFBundleLocalizations</key>
    <array><string>zh-Hans</string><string>en</string><string>fr</string><string>ja</string><string>ko</string></array>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

SIGNING_ARGS=()
if [ -n "${TOKEI_CODESIGN_KEYCHAIN:-}" ]; then
    SIGNING_ARGS=(--keychain "$TOKEI_CODESIGN_KEYCHAIN")
fi
codesign --force --deep --timestamp=none "${SIGNING_ARGS[@]}" --sign "$CODESIGN_IDENTITY" "$APP"
VERIFY_ARGS=()
if [ "$LOCAL_BUILD" = 0 ]; then
    # Check the final signature against the same leaf and identifier pinned by the updater.
    VERIFY_ARGS=(-R '=identifier "com.tokei.app" and certificate leaf = H"179db3fe8b760ece94a5ebb3d559c2e26c66b022"')
fi
codesign --verify --deep --strict "${VERIFY_ARGS[@]}" "$APP"
xattr -cr "$APP" 2>/dev/null || true
echo "Built: $(pwd)/$APP"

# 打包 DMG（含自定义背景 + 图标布局）
if [ "$LOCAL_BUILD" = 0 ]; then
    DMG="Meterly-v$VERSION.dmg"
    rm -f "$DMG"

    # 生成背景图
    BG_IMG="dmg_background.png"
    if [ ! -f "$BG_IMG" ] && command -v python3 &>/dev/null; then
        python3 dmg_bg.py 2>/dev/null || true
    fi

    TMP_DMG="/tmp/tokei_rw_$$.dmg"
    MOUNT_DIR="/tmp/tokei_mount_$$"

    # 创建可读写 DMG
    mkdir -p "$MOUNT_DIR"
    cp -R "$APP" "$MOUNT_DIR/"
    ln -s /Applications "$MOUNT_DIR/Applications"

    # 安装说明（可复制的 xattr 命令）
    cat > "$MOUNT_DIR/安装说明.txt" <<'INSTALL'
Meterly 安装说明
==============

1. 将 Meterly.app 拖入 Applications 文件夹

2. 首次打开如被 macOS 拦截，请在终端运行:

   sudo xattr -rd com.apple.quarantine /Applications/Meterly.app

3. 重新打开 Meterly.app 即可

更多信息: https://github.com/pepsile/meterly/releases
INSTALL

    # 复制背景图到隐藏目录
    if [ -f "$BG_IMG" ]; then
        mkdir -p "$MOUNT_DIR/.background"
        cp "$BG_IMG" "$MOUNT_DIR/.background/bg.png"
    fi

    hdiutil create -volname "Meterly" -srcfolder "$MOUNT_DIR" -ov -format UDRW "$TMP_DMG" 2>/dev/null
    rm -rf "$MOUNT_DIR"

    # 挂载并用 AppleScript 设置窗口样式
    ATTACH_OUTPUT="$(hdiutil attach -readwrite -noverify "$TMP_DMG")"
    DEVICE="$(echo "$ATTACH_OUTPUT" | awk '/^\/dev\/disk/ {print $1; exit}')"
    VOLUME_PATH="$(echo "$ATTACH_OUTPUT" | sed -n 's|^.*\(/Volumes/.*\)$|\1|p' | head -n 1)"
    if [ -z "$DEVICE" ]; then
        echo "无法识别已挂载 DMG 的设备" >&2
        exit 1
    fi
    sleep 1

    # 新版 hdiutil 可能只附加设备而不返回 /Volumes 挂载点；窗口装饰是可选项。
    if [ -n "$VOLUME_PATH" ] && [ -d "$VOLUME_PATH" ]; then
        [ -d "$VOLUME_PATH/.background" ] \
            && SetFile -a V "$VOLUME_PATH/.background" 2>/dev/null || true
        [ -d "$VOLUME_PATH/.fseventsd" ] \
            && SetFile -a V "$VOLUME_PATH/.fseventsd" 2>/dev/null || true
    fi

    if [ "${TOKEI_SKIP_DMG_STYLE:-0}" != 1 ] && [ -n "$VOLUME_PATH" ] && [ -f "$VOLUME_PATH/.background/bg.png" ]; then
        osascript <<'APPLE' || true
tell application "Finder"
    tell disk "Meterly"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set bounds of container window to {200, 120, 860, 520}
        set theViewOptions to icon view options of container window
        set arrangement of theViewOptions to not arranged
        set icon size of theViewOptions to 80
        set background picture of theViewOptions to file ".background:bg.png"
        set position of item "Meterly.app" of container window to {150, 175}
        set position of item "Applications" of container window to {510, 175}
        set position of item "安装说明.txt" of container window to {150, 310}
        close
        open
        delay 1
        close
    end tell
end tell
APPLE
    fi

    sync
    if command -v diskutil &>/dev/null; then
        EJECT_COMMAND=(diskutil eject "$DEVICE")
    else
        EJECT_COMMAND=(hdiutil detach "$DEVICE")
    fi
    EJECTED=0
    for _attempt in 1 2 3 4 5; do
        sleep 1
        if "${EJECT_COMMAND[@]}" >/dev/null 2>&1; then
            EJECTED=1
            break
        fi
    done
    if [ "$EJECTED" -ne 1 ]; then
        hdiutil detach -force "$DEVICE" 2>/dev/null
    fi
    sleep 1

    # 转为压缩只读 DMG
    hdiutil convert "$TMP_DMG" -format UDZO -o "$DMG" 2>/dev/null
    rm -f "$TMP_DMG"
    echo "DMG: $(pwd)/$DMG"

fi
