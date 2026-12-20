#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
THEOS="${THEOS:-/home/fatima/theos}"
SDK="$THEOS/sdks/iPhoneOS16.5.sdk"
BIN="$THEOS/toolchain/linux/iphone/bin"
RT="$THEOS/toolchain/linux/iphone/lib/clang/13.0.0/lib/darwin/libclang_rt.ios.a"
LDID="$(command -v ldid || echo "$THEOS/toolchain/linux/iphone/bin/ldid")"
VERSION="0.2.3"
PKG="com.zeroahmed.gcamjb"

rm -rf "$ROOT/build"
mkdir -p "$ROOT/build"

echo "==> Compiling JetsamHelper.c (arm64-apple-ios14.0)"
"$BIN/clang" -target arm64-apple-ios14.0 -isysroot "$SDK" -ISources -O2 \
  -c "$ROOT/Sources/JetsamHelper.c" -o "$ROOT/build/JetsamHelper.o"

echo "==> Compiling & linking Swift sources with Mach-O ld64"
PATH="$BIN:$PATH" "$BIN/swiftc" \
  -resource-dir "$THEOS/toolchain/linux/iphone/lib/swift" \
  -target arm64-apple-ios14.0 \
  -sdk "$SDK" \
  -import-objc-header "$ROOT/Sources/GCamJB-Bridging-Header.h" \
  -O \
  -module-name GCamJB \
  -Xlinker -rpath -Xlinker /usr/lib/swift \
  -tools-directory "$BIN" \
  -framework UIKit -framework SwiftUI -framework Foundation -framework AVFoundation \
  -framework CoreMedia -framework CoreVideo -framework CoreImage -framework CoreMotion \
  -framework Metal -framework MetalKit -framework Photos -framework Accelerate -framework ImageIO \
  "$ROOT/build/JetsamHelper.o" \
  "$RT" \
  "$ROOT"/Sources/*.swift \
  -o "$ROOT/build/GCamJB"

echo "==> Signing with entitlements.plist"
"$LDID" -S"$ROOT/entitlements.plist" "$ROOT/build/GCamJB"

stage_deb() {
  local arch="$1"
  local app_dir="$2"
  local stage="$ROOT/build/stage_${arch}"
  rm -rf "$stage"
  mkdir -p "$stage/DEBIAN" "$stage${app_dir}"
  cp "$ROOT/build/GCamJB" "$stage${app_dir}/GCamJB"
  chmod 0755 "$stage${app_dir}/GCamJB"
  cp "$ROOT/Resources/Info.plist" "$stage${app_dir}/Info.plist"
  cp "$ROOT/Resources/"AppIcon*.png "$stage${app_dir}/"
  sed "s/^Architecture:.*/Architecture: ${arch}/" "$ROOT/control" > "$stage/DEBIAN/control"
  cat > "$stage/DEBIAN/postinst" <<EOF
#!/bin/sh
if command -v uicache >/dev/null 2>&1; then
  uicache -p ${app_dir} >/dev/null 2>&1 || true
fi
exit 0
EOF
  chmod 0755 "$stage/DEBIAN/postinst"
  dpkg-deb -b "$stage" "$ROOT/build/${PKG}_${VERSION}_${arch}.deb"
}

echo "==> Packaging rootful (iphoneos-arm) and rootless (iphoneos-arm64) .debs"
stage_deb "iphoneos-arm" "/Applications/GCamJB.app"
stage_deb "iphoneos-arm64" "/var/jb/Applications/GCamJB.app"

echo "==> Packaging TrollStore IPA"
mkdir -p "$ROOT/build/ipa/Payload/GCamJB.app"
cp "$ROOT/build/GCamJB" "$ROOT/build/ipa/Payload/GCamJB.app/GCamJB"
chmod 0755 "$ROOT/build/ipa/Payload/GCamJB.app/GCamJB"
cp "$ROOT/Resources/Info.plist" "$ROOT/build/ipa/Payload/GCamJB.app/Info.plist"
cp "$ROOT/Resources/"AppIcon*.png "$ROOT/build/ipa/Payload/GCamJB.app/"
(cd "$ROOT/build/ipa" && zip -qr "$ROOT/build/GCamJB.ipa" Payload)

ls -lh "$ROOT/build/"*.deb "$ROOT/build/GCamJB.ipa"
