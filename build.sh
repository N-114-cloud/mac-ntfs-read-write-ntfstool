#!/bin/bash
# Build from this directory with the macOS 26+ SDK and Swift 5 language mode.
set -euo pipefail
cd "$(dirname "$0")"
export LC_ALL=C TZ=UTC COPYFILE_DISABLE=1
name='Mac NTFS Remount'
executable=MacNTFSRemount
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
archive="mac-ntfs-remount-$version.zip"
bundle="$name.app"
for f in main.swift Core.swift App.swift Icon.swift Info.plist LICENSE README.md; do
    [[ -f "$f" && ! -L "$f" ]] || { echo "Missing or linked input: $f" >&2; exit 1; }
done
[[ ! -L dist ]] || { echo 'Refusing to write through a dist symlink.' >&2; exit 1; }
mkdir -p dist
for f in "dist/$bundle" "dist/$archive"; do
    [[ ! -L "$f" ]] || { echo "Refusing to replace a symlink: $f" >&2; exit 1; }
done
# Replace only an intact prior build. Leave all other files in dist alone.
stamp="dist/.mac-ntfs-remount-$version.sha256"
fingerprint() {
    (
        cd "$1"
        find "$bundle" "$archive" -print | sort
        find "$bundle" "$archive" -type f -exec shasum -a 256 {} + | sort
    ) | shasum -a 256
}
if [[ -e "dist/$bundle" || -e "dist/$archive" ]]; then
    if [[ ! -d "dist/$bundle" || ! -f "dist/$archive" || ! -f "$stamp" ]] ||
        ! fingerprint dist | cmp -s - "$stamp"; then
        echo 'Move existing or modified build outputs aside before building.' >&2
        exit 1
    fi
fi
[[ ! -L "$stamp" && ! -d "$stamp" ]] || exit 1
stage=$(mktemp -d dist/.remount.XXXXXXXX)
trap 'rm -rf -- "$stage"' EXIT
payload="$stage/package"
app="$payload/$bundle"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -X Info.plist "$app/Contents/Info.plist"
xcrun swift -swift-version 5 Icon.swift "$stage/AppIcon.iconset"
iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
for arch in arm64 x86_64; do
    xcrun swiftc -swift-version 5 -O -target "$arch-apple-macos26.0" \
        -module-name "$executable" -file-prefix-map "$PWD=." \
        main.swift Core.swift App.swift -o "$stage/$arch"
done
binary="$app/Contents/MacOS/$executable"
xcrun lipo -create "$stage/arm64" "$stage/x86_64" -output "$binary"
case "$(xcrun lipo -archs "$binary")" in
    "arm64 x86_64"|"x86_64 arm64") ;;
    *) echo "Universal binary verification failed" >&2; exit 1 ;;
esac
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --all-architectures "$app"
cp -X LICENSE README.md "$payload/"
chmod 644 "$payload/LICENSE" "$payload/README.md"
# Normalize ZIP timestamps and exclude Finder metadata and resource forks.
find "$payload" -exec touch -t 200101010000 {} +
ditto -c -k --norsrc --noextattr --noacl "$payload" "$stage/$archive"
unzip -tq "$stage/$archive"
mv "$app" "$stage/$bundle"
fingerprint "$stage" > "$stage/fingerprint"
if [[ -d "dist/$bundle" ]]; then mv "dist/$bundle" "$stage/previous.app"; fi
mv "$stage/$bundle" "dist/$bundle"
mv "$stage/$archive" "dist/$archive"
mv "$stage/fingerprint" "$stamp"
printf 'Built dist/%s and dist/%s\n' "$bundle" "$archive"
