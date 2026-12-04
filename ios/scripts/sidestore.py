import argparse
from datetime import datetime, timezone
from hashlib import sha256
import json
import plistlib
from pathlib import Path
import re
import shutil
import subprocess
import zipfile


IOS = Path(__file__).resolve().parent.parent
BUNDLE_ID = "family.yearly.app.sidestore"
PACKAGING_PREFIX = "0000000000"
EXTENSIONS = {
    "YearlyShare": (".share", "com.apple.share-services"),
    "YearlyAction": (".action", "com.apple.ui-services"),
}
PRIVATE_BUILD_KEYS = ("YearlyDefaultSiteURL", "YearlyPrivacyPolicyURL", "YearlySupportURL")


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def read_plist(path):
    return plistlib.loads(path.read_bytes())


def build(work, version):
    subprocess.run([
        "xcodebuild", "-project", str(IOS / "Yearly.xcodeproj"), "-scheme", "Yearly",
        "-configuration", "Release", "-sdk", "iphoneos", "-destination", "generic/platform=iOS",
        "-derivedDataPath", str(work / "DerivedData"), "CODE_SIGNING_ALLOWED=NO",
        "DEVELOPMENT_TEAM=", "PROVISIONING_PROFILE_SPECIFIER=", "ARCHS=arm64",
        f"YEARLY_APP_BUNDLE_ID={BUNDLE_ID}", f"MARKETING_VERSION={version}",
        f"CURRENT_PROJECT_VERSION={version}", "YEARLY_SITE_URL=", "YEARLY_PRIVACY_URL=",
        "YEARLY_SUPPORT_URL=", "-quiet", "build",
    ], check=True)
    app = work / "Payload/Yearly.app"
    app.parent.mkdir()
    shutil.copytree(work / "DerivedData/Build/Products/Release-iphoneos/Yearly.app", app)
    return app


def verify_and_sign(work, app, version):
    info = read_plist(app / "Info.plist")
    minimum = info["MinimumOSVersion"]
    require(re.fullmatch(r"\d+(\.\d+){1,2}", minimum), "Invalid iOS deployment target")
    require(all(not info.get(key) for key in PRIVATE_BUILD_KEYS), "Unexpected private build setting")
    require(info.get("BGTaskSchedulerPermittedIdentifiers") == [f"{BUNDLE_ID}.upload-retry"],
            "Invalid background upload identifier")
    for resource in ("Assets.car", "PrivacyInfo.xcprivacy", "MainlandMapBoundary.json"):
        require((app / resource).is_file() and (app / resource).stat().st_size > 0,
                f"Missing required resource: {resource}")
    extensions = app / "PlugIns"
    require({path.name for path in extensions.iterdir()} == {f"{name}.appex" for name in EXTENSIONS},
            "Unexpected embedded extensions")
    for name, (suffix, point) in [*EXTENSIONS.items(), ("Yearly", ("", None))]:
        bundle = extensions / f"{name}.appex" if point else app
        bundle_info = read_plist(bundle / "Info.plist")
        require(bundle_info["CFBundleIdentifier"] == BUNDLE_ID + suffix, f"Wrong bundle ID: {name}")
        require(bundle_info["CFBundleShortVersionString"] == bundle_info["CFBundleVersion"] == version,
                f"Wrong version: {name}")
        require(bundle_info["MinimumOSVersion"] == minimum, f"Mismatched deployment target: {name}")
        require(bundle_info["CFBundleSupportedPlatforms"] == ["iPhoneOS"], f"Not an iPhoneOS build: {name}")
        if point:
            extension = bundle_info["NSExtension"]
            require(extension["NSExtensionPointIdentifier"] == point, f"Wrong extension point: {name}")
            require(extension["NSExtensionAttributes"].get("NSExtensionActivationRule"),
                    f"Missing activation rule: {name}")
        executable = bundle / bundle_info["CFBundleExecutable"]
        require(subprocess.check_output(["lipo", "-archs", executable], text=True).strip() == "arm64",
                f"Not arm64: {name}")
        platform = subprocess.check_output(["xcrun", "vtool", "-show-build", executable], text=True)
        require(re.search(r"^\s*platform IOS\s*$", platform, re.MULTILINE), f"Wrong Mach-O platform: {name}")

        # SideSign reads the incoming Mach-O entitlements. Give it a team-neutral
        # placeholder prefix that it will replace with the phone's profile Team ID.
        groups = [f"{PACKAGING_PREFIX}.{BUNDLE_ID}"]
        declared = read_plist(IOS / name / f"{name}.entitlements")
        require(declared == {"keychain-access-groups": ["$(AppIdentifierPrefix)$(YEARLY_APP_BUNDLE_ID)"]},
                f"Review changed signing capabilities before publishing: {name}")
        entitlements = {"keychain-access-groups": groups}
        path = work / f"{name}.entitlements"
        path.write_bytes(plistlib.dumps(entitlements))
        subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none",
                        "--generate-entitlement-der", "--entitlements", path, bundle], check=True)
        embedded = subprocess.check_output(["codesign", "--display", "--xml", "--entitlements", "-", bundle])
        require(plistlib.loads(embedded) == entitlements, f"Wrong packaged entitlements: {name}")

    require(not any(app.rglob("embedded.mobileprovision")), "Unexpected device provisioning profile")
    require(not any(path.suffix.lower() in {".p12", ".p8", ".mobileprovision", ".pem"} for path in app.rglob("*")),
            "Unexpected signing material")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    return info


def write_source(work, repository, number, commit, info, ipa):
    releases = f"https://github.com/{repository}/releases"
    assets = f"{releases}/download/ios-sidestore-{number}"
    source_url = f"{releases}/latest/download/source.json"
    version = {
        "version": info["CFBundleShortVersionString"],
        "buildVersion": info["CFBundleVersion"],
        "date": datetime.now(timezone.utc).date().isoformat(),
        "localizedDescription": f"Git {commit[:12]}",
        "downloadURL": f"{assets}/{ipa.name}",
        "size": ipa.stat().st_size,
        "sha256": sha256(ipa.read_bytes()).hexdigest(),
        "minOSVersion": info["MinimumOSVersion"],
    }
    previous_file = work / "previous.json"
    history = []
    if previous_file.exists():
        previous, = json.loads(previous_file.read_text())["apps"]
        require(previous["bundleIdentifier"] == BUNDLE_ID, "Previous source belongs to another app")
        history = previous["versions"]
        require(tuple(map(int, history[0]["version"].split("."))) < tuple(map(int, version["version"].split("."))),
                "Source update would decrease its version")

    source = {
        "name": "Yearly SideStore",
        "identifier": "family.yearly.sidestore.source",
        "sourceURL": source_url,
        "apps": [{
            "name": "Yearly SideStore",
            "bundleIdentifier": info["CFBundleIdentifier"],
            "developerName": "Yearly",
            "localizedDescription": "家庭影像档案。SideStore 独立安装版。",
            "iconURL": f"{assets}/icon.png",
            "appPermissions": {
                "entitlements": ["keychain-access-groups"],
                "privacy": {key: value for key, value in info.items() if "UsageDescription" in key},
            },
            "versions": [version, *history],
        }],
    }
    (work / "source.json").write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    shutil.copyfile(IOS / "Yearly/Assets.xcassets/AppIcon.appiconset/AppIcon-Light.png", work / "icon.png")
    (work / "version.txt").write_text(version["version"] + "\n")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("work", type=Path)
    parser.add_argument("repository")
    parser.add_argument("run_number", type=int)
    parser.add_argument("commit")
    args = parser.parse_args()
    number = args.run_number
    version = f"{1 + number // 10000}.{(number // 100) % 100}.{number % 100}"
    work = args.work.resolve()
    app = build(work, version)
    info = verify_and_sign(work, app, version)
    ipa = work / "Yearly.ipa"
    subprocess.run(["ditto", "-c", "-k", "--norsrc", "--keepParent", "Payload", ipa], cwd=work, check=True)
    with zipfile.ZipFile(ipa) as archive:
        require(archive.testzip() is None, "Corrupt IPA")
        require(set(archive.namelist()) == {
            str(path.relative_to(work)) + ("/" if path.is_dir() else "")
            for path in work.joinpath("Payload").rglob("*")
        } | {"Payload/"}, "IPA contents differ from the verified bundle")
    write_source(work, args.repository, number, args.commit, info, ipa)
    print(f"Verified {BUNDLE_ID} {version}, iOS {info['MinimumOSVersion']}+, {ipa.stat().st_size} bytes")


if __name__ == "__main__":
    main()
