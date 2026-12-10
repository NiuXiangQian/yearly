#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ANDROID_PROJECT="$PROJECT_ROOT/android"
BUILD_ROOT="$PROJECT_ROOT/.local/android"
ACTION="${1:-verify}"
if [[ -z "${JAVA_HOME:-}" ]] || ! "$JAVA_HOME/bin/java" -version 2>&1 | head -1 | grep -q '"17\.'; then
    export JAVA_HOME="$(/usr/libexec/java_home -v 17)"
fi
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
mkdir -p "$BUILD_ROOT"

publish_release() {
    local apk="$1"
    local build_tools="$ANDROID_HOME/build-tools/34.0.0"
    local release_certificate="eecbaaff4d4c11a61e1c77f19d4110c6a3fe3c1491cf5c531eef774767650d9f"
    local download_url="https://refblogs.com/yearly/download/android/latest.apk"
    local qr_url="https://refblogs.com/yearly/download/android/qr.png"
    local signer badging version_code version_name sha256
    local package_line="^package: name='family\.yearly\.app' versionCode='([1-9][0-9]{0,9})' versionName='([A-Za-z0-9][A-Za-z0-9._-]{0,63})'"
    signer="$("$build_tools/apksigner" verify --print-certs "$apk")"
    printf '%s\n' "$signer"
    if [[ "$(printf '%s\n' "$signer" | awk '/^Signer #[0-9]+ certificate SHA-256 digest: / {print $NF}')" != "$release_certificate" ]]; then
        echo 'Android 发布需要现有的 Yearly Release 签名证书。' >&2
        return 1
    fi
    badging="$("$build_tools/aapt" dump badging "$apk")"
    if [[ ! "$badging" =~ $package_line ]]; then
        echo '无法确认 APK 的包名或版本。' >&2
        return 1
    fi
    version_code="${BASH_REMATCH[1]}"
    version_name="${BASH_REMATCH[2]}"
    sha256="$(shasum -a 256 "$apk" | awk '{print $1}')"

    local host="${YEARLY_ANDROID_RELEASE_SSH_HOST:-yearly-ios-signing}"
    local ssh_config="${YEARLY_ANDROID_RELEASE_SSH_CONFIG:-$HOME/.config/yearly/ios-signing-ssh.conf}"
    local ssh_options=(-T -o StrictHostKeyChecking=yes -o ConnectTimeout=10)
    if [[ -f "$ssh_config" ]]; then ssh_options+=(-F "$ssh_config"); fi
    (
        local askpass="$PROJECT_ROOT/.local/system-password-autofill/ssh-askpass"
        if [[ -z "${SSH_ASKPASS:-}" && -x "$askpass" ]]; then
            export SSH_ASKPASS="$askpass" SSH_ASKPASS_REQUIRE=force
        fi
        ssh "${ssh_options[@]}" -- "$host" /usr/local/bin/yearly-android-release \
            "$version_code" "$version_name" "$sha256" < "$apk"
    )
    curl --fail --silent --show-error --max-time 15 https://refblogs.com/yearly/download/android/latest.json |
        python3 -c '
import json
import sys

manifest = json.load(sys.stdin)
published = manifest["versionCode"]
uploaded = int(sys.argv[1])
if published < uploaded:
    sys.exit("The public Android version did not advance after publishing.")
if published == uploaded and manifest["sha256"] != sys.argv[2]:
    sys.exit("This Android version code is already published with a different APK. Increase versionCode to publish an update.")
' "$version_code" "$sha256"
    curl --fail --silent --show-error --head --max-time 15 --output /dev/null "$download_url"
    printf 'Android download: %s\nAndroid QR: %s\n' "$download_url" "$qr_url"
}

case "$ACTION" in
    verify)
        "$ANDROID_PROJECT/gradlew" -p "$ANDROID_PROJECT" :app:testDebugUnitTest :app:lintDebug :app:assembleDebug
        ;;
    debug)
        "$ANDROID_PROJECT/gradlew" -p "$ANDROID_PROJECT" :app:assembleDebug
        cp "$ANDROID_PROJECT/app/build/outputs/apk/debug/app-debug.apk" "$BUILD_ROOT/Yearly-debug.apk"
        ;;
    release)
        if [[ ! -f "$BUILD_ROOT/signing.properties" ]]; then
            umask 077
            export YEARLY_ANDROID_STORE_PASSWORD="$(openssl rand -hex 24)"
            "$JAVA_HOME/bin/keytool" -genkeypair -keystore "$BUILD_ROOT/yearly-personal.p12" \
                -storetype PKCS12 -storepass:env YEARLY_ANDROID_STORE_PASSWORD \
                -keypass:env YEARLY_ANDROID_STORE_PASSWORD -alias yearly \
                -keyalg RSA -keysize 3072 -validity 10000 -dname 'CN=Yearly Personal'
            cat > "$BUILD_ROOT/signing.properties" <<PROPERTIES
storeFile=$BUILD_ROOT/yearly-personal.p12
storePassword=$YEARLY_ANDROID_STORE_PASSWORD
keyAlias=yearly
keyPassword=$YEARLY_ANDROID_STORE_PASSWORD
PROPERTIES
            unset YEARLY_ANDROID_STORE_PASSWORD
        fi
        "$ANDROID_PROJECT/gradlew" -p "$ANDROID_PROJECT" :app:assembleRelease
        release_apk="$(mktemp "$BUILD_ROOT/.release.XXXXXXXX")"
        trap 'if [[ -f "$release_apk" ]]; then unlink "$release_apk"; fi' EXIT
        cp "$ANDROID_PROJECT/app/build/outputs/apk/release/app-release.apk" "$release_apk"
        publish_release "$release_apk"
        mv -f "$release_apk" "$BUILD_ROOT/Yearly-android.apk"
        ;;
    install)
        : "${YEARLY_ANDROID_DEVICE:?Set the authorized adb device serial}"
        "$ANDROID_HOME/platform-tools/adb" -s "$YEARLY_ANDROID_DEVICE" install -r "$BUILD_ROOT/Yearly-android.apk"
        ;;
    *) echo 'Usage: ./scripts/android.sh verify | debug | release | install' >&2; exit 2 ;;
esac
