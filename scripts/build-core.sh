#!/bin/sh
# Build core/cmd/lightcore as a static C library and wrap it as
# swift/LightCore/Frameworks/CLightCore.xcframework, which the LightCore Swift
# package links (ADR 0001). Apple silicon only, macOS 27 and later.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
out="$root/swift/LightCore/Frameworks/CLightCore.xcframework"
build="$root/.build/core"
lib="$out/macos-arm64"

rm -rf "$out" "$build"
mkdir -p "$build" "$lib/Headers"

(
	cd "$root/core"
	CGO_ENABLED=1 GOOS=darwin GOARCH=arm64 \
		MACOSX_DEPLOYMENT_TARGET=27.0 CGO_CFLAGS="-mmacosx-version-min=27.0" CGO_LDFLAGS="-mmacosx-version-min=27.0" \
		go build -trimpath -buildmode=c-archive -o "$build/liblightcore.a" ./cmd/lightcore
)

cp "$build/liblightcore.a" "$lib/liblightcore.a"
cp "$build/liblightcore.h" "$lib/Headers/liblightcore.h"
cat >"$lib/Headers/module.modulemap" <<'MAP'
module CLightCore {
    header "liblightcore.h"
    export *
}
MAP
# The layout xcodebuild -create-xcframework writes for one static library.
cat >"$out/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>AvailableLibraries</key>
	<array>
		<dict>
			<key>BinaryPath</key>
			<string>liblightcore.a</string>
			<key>HeadersPath</key>
			<string>Headers</string>
			<key>LibraryIdentifier</key>
			<string>macos-arm64</string>
			<key>LibraryPath</key>
			<string>liblightcore.a</string>
			<key>SupportedArchitectures</key>
			<array>
				<string>arm64</string>
			</array>
			<key>SupportedPlatform</key>
			<string>macos</string>
		</dict>
	</array>
	<key>CFBundlePackageType</key>
	<string>XFWK</string>
	<key>XCFrameworkFormatVersion</key>
	<string>1.0</string>
</dict>
</plist>
PLIST
echo "Built $out ($(du -sh "$lib/liblightcore.a" | cut -f1))"
