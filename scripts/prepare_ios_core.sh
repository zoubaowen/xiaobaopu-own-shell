#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then echo 'macOS with Xcode is required.' >&2; exit 1; fi
version="$(sed -n 's/^version:[[:space:]]*//p' "$ROOT/pubspec.yaml" | tr -d '\r')"
if [[ "$version" != '1.0.207+220' ]]; then
  echo "No verified iOS archives for App version $version" >&2; exit 1
fi
core="$ROOT/prebuilt/core"
# SHA256 pinned for core-v1.0.207+220 at 7d1b53e0c7acb9f469a10b2c2e7730362eee20c5; verified from novel-core Release metadata.
(
  cd "$core"
  shasum -a 256 -c <<'SUMS'
94950460728638fcafe610316e9a5d3d61b4876b41bb6161c4c8abcd8fd108f0  fqapi_core-1.0.207+220-ios-arm64.a
834608bed3aeafe450b1fd0dcad2e1e03601a9fe62983dc1d531e922e2071ab1  fqapi_core-1.0.207+220-ios-sim-arm64.a
87d712eeb72882ee187e2c10ca687d8d07671fa36987d3f6939607e1509b4078  fqapi_core-1.0.207+220-ios-sim-x86_64.a
SUMS
)
device="$core/fqapi_core-$version-ios-arm64.a"
sim_arm="$core/fqapi_core-$version-ios-sim-arm64.a"
sim_intel="$core/fqapi_core-$version-ios-sim-x86_64.a"
xcrun lipo "$device" -verify_arch arm64
xcrun lipo "$sim_arm" -verify_arch arm64
xcrun lipo "$sim_intel" -verify_arch x86_64
mkdir -p "$ROOT/ios/Frameworks/iphoneos" "$ROOT/ios/Frameworks/iphonesimulator"
cp "$device" "$ROOT/ios/Frameworks/iphoneos/libfqapi_core.a"
# Only simulator slices may share a fat archive; device arm64 has a different platform.
xcrun lipo -create "$sim_arm" "$sim_intel" -output "$ROOT/ios/Frameworks/iphonesimulator/libfqapi_core.a"
xcrun lipo "$ROOT/ios/Frameworks/iphonesimulator/libfqapi_core.a" -verify_arch arm64 x86_64
