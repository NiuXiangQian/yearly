#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IOS_ROOT="$PROJECT_ROOT/ios"
BUILD_ROOT="$PROJECT_ROOT/.local/ios"
ACTION="${1:-help}"

usage() {
  cat <<'USAGE'
Usage: ./scripts/ios.sh verify | test-large | test-inbox | build | device | archive | export
       ./scripts/ios.sh signing-check | signing-publish [identity.p12] | signing-fetch-key <path>
  verify   Check Swift sources, upload mocks, origin policy and project metadata (macOS CLI tools).
  test-inbox  Test notifications, photo read state, guest previews and the date rail on the iPhone 15 simulator.
  test-large  Run synthetic 1 GiB streaming and multipart tests without network access.
  build    Build unsigned Debug and Release for an iPhone 15 simulator (full Xcode required).
  device   Build for your iPhone using shared server profiles and save its signing record.
  archive  Create a signed archive for App Store Connect; no upload.
  export   Export an existing archive as an App Store IPA; no upload.

archive requires environment variables:
  YEARLY_TEAM_ID, YEARLY_BUNDLE_ID, YEARLY_SITE_URL,
  YEARLY_PRIVACY_URL, YEARLY_SUPPORT_URL
Optional: YEARLY_VERSION (default 1.0), YEARLY_BUILD_NUMBER (default 1).
export requires YEARLY_TEAM_ID and the archive created above.
Use Xcode Organizer to validate the archive and upload after reviewing it.
device requires YEARLY_DEVICE_ID, Python 3.10+ and SSH access to the signing server. See ios/README.md.
Set YEARLY_DEVICE_CONFIGURATION=Release YEARLY_BUILD_WITHOUT_PHONE=1 to prebuild for a disconnected phone.
signing-check verifies the identity and all three device profiles.
signing-publish publishes validated device profiles and optionally a password-protected .p12.
signing-fetch-key downloads the shared .p12 for one-time import into Keychain.
Personal installation does not require archive/export, App Store Connect or paid membership.
USAGE
}

verify() {
  mkdir -p "$BUILD_ROOT"
  plutil -lint "$IOS_ROOT/Yearly/Info.plist" "$IOS_ROOT/YearlyShare/Info.plist" "$IOS_ROOT/Yearly/Yearly.entitlements" "$IOS_ROOT/YearlyShare/YearlyShare.entitlements" "$IOS_ROOT/Yearly/PrivacyInfo.xcprivacy" "$IOS_ROOT/Yearly.xcodeproj/project.pbxproj"
  plutil -lint "$IOS_ROOT/YearlyAction/Info.plist" "$IOS_ROOT/YearlyAction/YearlyAction.entitlements"
  python3 "$IOS_ROOT/scripts/verify-project.py"
  python3 -m unittest discover -s "$IOS_ROOT/Tests" -p 'test_*.py'
  swiftc -frontend -parse "$IOS_ROOT"/Yearly/*.swift "$IOS_ROOT"/YearlyShare/*.swift
  swiftc "$IOS_ROOT/Yearly/SiteOrigin.swift" "$IOS_ROOT/Tests/main.swift" -o "$BUILD_ROOT/policy-tests"
  "$BUILD_ROOT/policy-tests"
  cp "$IOS_ROOT/Yearly/MainlandMapBoundary.json" "$BUILD_ROOT/"
  swiftc "$IOS_ROOT/Yearly/NativeMapProjection.swift" "$IOS_ROOT/Tests/NativeMapProjectionTests.swift" -o "$BUILD_ROOT/map-projection-tests"
  "$BUILD_ROOT/map-projection-tests"
  swiftc -typecheck "$IOS_ROOT/Yearly/UploadCore.swift" "$IOS_ROOT/Yearly/SiteOrigin.swift" \
    "$IOS_ROOT/Yearly/UploadAPI.swift" "$IOS_ROOT/Yearly/OriginalMetadata.swift" \
    "$IOS_ROOT/Yearly/PhotoOriginals.swift" "$IOS_ROOT/Yearly/UploadQueue.swift" "$IOS_ROOT/Yearly/UploadPreferences.swift" "$IOS_ROOT/Yearly/NativeSession.swift" "$IOS_ROOT/Yearly/SharedPhotoImport.swift"
  swiftc -O "$IOS_ROOT/Yearly/UploadCore.swift" "$IOS_ROOT/Yearly/OriginalMetadata.swift" \
    "$IOS_ROOT/Tests/UploadTests.swift" -o "$BUILD_ROOT/upload-tests"
  "$BUILD_ROOT/upload-tests"
  swiftc "$IOS_ROOT/Yearly/UploadCore.swift" "$IOS_ROOT/Yearly/SiteOrigin.swift" \
    "$IOS_ROOT/Yearly/UploadAPI.swift" "$IOS_ROOT/Tests/UploadAPITests.swift" -o "$BUILD_ROOT/upload-api-tests"
  "$BUILD_ROOT/upload-api-tests"
  swiftc "$IOS_ROOT/Yearly/UploadCore.swift" "$IOS_ROOT/Yearly/SiteOrigin.swift" \
    "$IOS_ROOT/Yearly/UploadAPI.swift" "$IOS_ROOT/Yearly/NativeSession.swift" \
    "$IOS_ROOT/Yearly/UploadQueue.swift" "$IOS_ROOT/Yearly/UploadPreferences.swift" "$IOS_ROOT/Yearly/PhotoOriginals.swift" \
    "$IOS_ROOT/Yearly/OriginalMetadata.swift" "$IOS_ROOT/Yearly/SharedPhotoImport.swift" \
    "$IOS_ROOT/Tests/BackgroundUploadTests.swift" -o "$BUILD_ROOT/background-upload-tests"
  "$BUILD_ROOT/background-upload-tests"
  swiftc "$IOS_ROOT/Yearly/UploadCore.swift" "$IOS_ROOT/Yearly/SiteOrigin.swift" \
    "$IOS_ROOT/Yearly/UploadAPI.swift" "$IOS_ROOT/Yearly/NativeSession.swift" "$IOS_ROOT/Yearly/NativeTimelineStore.swift" "$IOS_ROOT/Yearly/NativeSharingStore.swift" "$IOS_ROOT/Yearly/NativeAccountsStore.swift" "$IOS_ROOT/Yearly/NativeMemoryReviewStore.swift" \
    "$IOS_ROOT/Tests/NativeSessionTests.swift" -o "$BUILD_ROOT/native-session-tests"
  "$BUILD_ROOT/native-session-tests"
  swiftc "$IOS_ROOT/Yearly/UploadCore.swift" "$IOS_ROOT/Yearly/SiteOrigin.swift" \
    "$IOS_ROOT/Yearly/UploadAPI.swift" "$IOS_ROOT/Yearly/NativeSession.swift" "$IOS_ROOT/Yearly/NativeTimelineStore.swift" "$IOS_ROOT/Yearly/NativeSharingStore.swift" \
    "$IOS_ROOT/Yearly/NativeMemoryReviewStore.swift" "$IOS_ROOT/Yearly/NativeSmartOrganization.swift" "$IOS_ROOT/Tests/MemoryReviewFixtures.swift" "$IOS_ROOT/Tests/NativeSmartOrganizationTests.swift" \
    "$IOS_ROOT/Tests/MemoryReviewTests.swift" -o "$BUILD_ROOT/memory-review-tests"
  "$BUILD_ROOT/memory-review-tests"
  swiftc "$IOS_ROOT/Yearly/SiteOrigin.swift" "$IOS_ROOT/Yearly/UploadPreferences.swift" \
    "$IOS_ROOT/Tests/UploadPreferencesTests.swift" -o "$BUILD_ROOT/upload-preferences-tests"
  "$BUILD_ROOT/upload-preferences-tests"
  swiftc "$IOS_ROOT/Yearly/NativeInputHistory.swift" \
    "$IOS_ROOT/Tests/NativeInputHistoryTests.swift" -o "$BUILD_ROOT/input-history-tests"
  "$BUILD_ROOT/input-history-tests"
  swiftc "$IOS_ROOT/Yearly/UploadCore.swift" "$IOS_ROOT/Yearly/SiteOrigin.swift" \
    "$IOS_ROOT/Yearly/OriginalMetadata.swift" "$IOS_ROOT/Yearly/PhotoOriginals.swift" "$IOS_ROOT/Yearly/SharedPhotoImport.swift" \
    "$IOS_ROOT/Tests/SharedMediaFixtures.swift" "$IOS_ROOT/Tests/SharedPhotoImportTests.swift" -o "$BUILD_ROOT/shared-photo-tests"
  "$BUILD_ROOT/shared-photo-tests"
  swiftc "$IOS_ROOT/Yearly/UploadCore.swift" "$IOS_ROOT/Yearly/SiteOrigin.swift" \
    "$IOS_ROOT/Yearly/UploadAPI.swift" "$IOS_ROOT/Yearly/NativeSession.swift" "$IOS_ROOT/Yearly/NativeTimelineStore.swift" "$IOS_ROOT/Yearly/NativeSharingStore.swift" \
    "$IOS_ROOT/Yearly/OriginalMetadata.swift" "$IOS_ROOT/Yearly/NativePreviewEncoder.swift" \
    "$IOS_ROOT/Tests/SharedMediaFixtures.swift" "$IOS_ROOT/Tests/NativePreviewExportTests.swift" -o "$BUILD_ROOT/preview-export-tests"
  "$BUILD_ROOT/preview-export-tests"
  swiftc "$IOS_ROOT/Yearly/UploadCore.swift" "$IOS_ROOT/Yearly/NativeVideoLoop.swift" \
    "$IOS_ROOT/Tests/SharedMediaFixtures.swift" "$IOS_ROOT/Tests/NativeVideoLoopTests.swift" -o "$BUILD_ROOT/video-loop-tests"
  "$BUILD_ROOT/video-loop-tests"
  swiftc -parse-as-library "$IOS_ROOT/Tests/ShareActivationTests.swift" -o "$BUILD_ROOT/share-activation-tests"
  "$BUILD_ROOT/share-activation-tests" "$IOS_ROOT/YearlyShare/Info.plist" "$IOS_ROOT/YearlyAction/Info.plist"
}

require_xcode() {
  if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
    echo '需要完整 Xcode 和 iOS SDK。安装后设置 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer 再运行。' >&2
    exit 1
  fi
}

case "$ACTION" in
  verify) verify ;;
  test-large)
    verify
    /usr/bin/time -l "$BUILD_ROOT/upload-tests" --large
    ;;
  device)
    require_xcode
    : "${YEARLY_DEVICE_ID:?Set your iPhone identifier from Xcode Devices}"
    exec python3 "$IOS_ROOT/scripts/device-signing.py" device "$YEARLY_DEVICE_ID"
    ;;
  signing-check|signing-publish|signing-fetch-key)
    shift
    exec python3 "$IOS_ROOT/scripts/device-signing.py" "${ACTION#signing-}" "$@"
    ;;
  build|test-inbox)
    require_xcode
    if [[ "$ACTION" == build ]]; then verify; fi
    simulator_type=com.apple.CoreSimulator.SimDeviceType.iPhone-15
    simulator_id="$(xcrun simctl list devices available --json | python3 -c '
import json
import sys

devices = [
    device
    for group in json.load(sys.stdin)["devices"].values()
    for device in group
    if device["deviceTypeIdentifier"] == sys.argv[1]
]
if devices:
    print(max(devices, key=lambda device: device.get("lastBootedAt", ""))["udid"])
' "$simulator_type")"
    if [[ -z "$simulator_id" ]]; then
      simulator_id="$(xcrun simctl create 'iPhone 15' "$simulator_type")"
    fi
    if [[ "$ACTION" == test-inbox ]]; then
      xcodebuild -project "$IOS_ROOT/Yearly.xcodeproj" -scheme Yearly \
        -configuration Debug -sdk iphonesimulator -destination "platform=iOS Simulator,id=$simulator_id" \
        -derivedDataPath "$BUILD_ROOT/InboxTests" -parallel-testing-enabled NO \
        -only-testing:InboxUITests CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES \
        YEARLY_APP_BUNDLE_ID=family.yearly.inbox-check YEARLY_SITE_URL=https://inbox.invalid/yearly/ \
        'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) YEARLY_INBOX_TESTS' test
      exit 0
    fi
    for configuration in Debug Release; do
      xcodebuild -project "$IOS_ROOT/Yearly.xcodeproj" -scheme Yearly \
        -configuration "$configuration" -sdk iphonesimulator -destination "platform=iOS Simulator,id=$simulator_id" \
        -derivedDataPath "$BUILD_ROOT/DerivedData" CODE_SIGNING_ALLOWED=NO build
    done
    ;;
  archive)
    : "${YEARLY_TEAM_ID:?Set your Apple Team ID}"
    : "${YEARLY_BUNDLE_ID:?Set your registered Bundle ID}"
    : "${YEARLY_SITE_URL:?Set your production HTTPS site}"
    : "${YEARLY_PRIVACY_URL:?Set your public privacy policy URL}"
    : "${YEARLY_SUPPORT_URL:?Set your public support URL}"
    python3 "$IOS_ROOT/scripts/validate-release.py"
    require_xcode
    verify
    # Separate archives by version/build; never silently replace an archive.
    ARCHIVE="$BUILD_ROOT/Yearly-${YEARLY_VERSION:-1.0}-${YEARLY_BUILD_NUMBER:-1}.xcarchive"
    if [[ -e "$ARCHIVE" ]]; then echo "Archive already exists: $ARCHIVE; increment YEARLY_BUILD_NUMBER." >&2; exit 1; fi
    xcodebuild -project "$IOS_ROOT/Yearly.xcodeproj" -scheme Yearly -configuration Release \
      -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
      -derivedDataPath "$BUILD_ROOT/DerivedData" \
      "DEVELOPMENT_TEAM=$YEARLY_TEAM_ID" "YEARLY_APP_BUNDLE_ID=$YEARLY_BUNDLE_ID" \
      "MARKETING_VERSION=${YEARLY_VERSION:-1.0}" "CURRENT_PROJECT_VERSION=${YEARLY_BUILD_NUMBER:-1}" \
      "YEARLY_SITE_URL=$YEARLY_SITE_URL" "YEARLY_PRIVACY_URL=$YEARLY_PRIVACY_URL" \
      "YEARLY_SUPPORT_URL=$YEARLY_SUPPORT_URL" archive
    echo "Archive created: $ARCHIVE"
    ;;
  export)
    : "${YEARLY_TEAM_ID:?Set your Apple Team ID}"
    require_xcode
    ARCHIVE="$BUILD_ROOT/Yearly-${YEARLY_VERSION:-1.0}-${YEARLY_BUILD_NUMBER:-1}.xcarchive"
    if [[ ! -d "$ARCHIVE" ]]; then echo 'Run archive first with the same version/build.' >&2; exit 1; fi
    EXPORT="$BUILD_ROOT/Export-${YEARLY_VERSION:-1.0}-${YEARLY_BUILD_NUMBER:-1}"
    if [[ -e "$EXPORT" ]]; then echo "Export already exists: $EXPORT" >&2; exit 1; fi
    mkdir -p "$BUILD_ROOT"
    python3 - "$BUILD_ROOT/ExportOptions.plist" <<'PY'
import os, plistlib, sys
with open(sys.argv[1], 'wb') as file:
    plistlib.dump({'method': 'app-store-connect', 'destination': 'export',
                  'signingStyle': 'automatic', 'teamID': os.environ['YEARLY_TEAM_ID'],
                  'manageAppVersionAndBuildNumber': False, 'uploadSymbols': True}, file)
PY
    xcodebuild -exportArchive -archivePath "$ARCHIVE" \
      -exportOptionsPlist "$BUILD_ROOT/ExportOptions.plist" -exportPath "$EXPORT"
    ;;
  help|--help|-h) usage ;;
  *) usage; exit 2 ;;
esac
