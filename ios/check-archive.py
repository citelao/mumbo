"""Checks an archived iOS app for problems that Apple would only report after an
upload. Needs no signing or Apple account.

Usage: python3 ios/check-archive.py path/to/Mumbo.xcarchive
"""

import plistlib
import re
import subprocess
import sys
from pathlib import Path

# Apple rejects uploads built with an older SDK than this.
# https://developer.apple.com/news/upcoming-requirements/
MINIMUM_SDK = 26

ORIENTATIONS = {
    "UIInterfaceOrientationPortrait",
    "UIInterfaceOrientationPortraitUpsideDown",
    "UIInterfaceOrientationLandscapeLeft",
    "UIInterfaceOrientationLandscapeRight",
}

# Apple wants a reason in the privacy manifest for using any of these, even from
# Rust. This finds them by name in the finished app, so it can miss some.
# https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype
APIS_NEEDING_REASONS = {
    "NSPrivacyAccessedAPICategoryFileTimestamp": (
        r"_(f|l)?stat(at)?|_f?getattrlist(at|bulk)?"
        r"|_NSFile(Creation|Modification)Date|_NSURL(Creation|ContentModification)DateKey"
        r"|fileModificationDate"
    ),
    "NSPrivacyAccessedAPICategorySystemBootTime": r"_mach_absolute_time|systemUptime",
    "NSPrivacyAccessedAPICategoryDiskSpace": (
        r"_f?statv?fs|_NSFileSystem(Free)?Size|_NSURLVolume(Available|Total)Capacity\w*Key"
    ),
    "NSPrivacyAccessedAPICategoryActiveKeyboards": r"activeInputModes",
    "NSPrivacyAccessedAPICategoryUserDefaults": r"_OBJC_CLASS_\$_NSUserDefaults",
}


def run(*command: str) -> str:
    return subprocess.run(command, check=True, capture_output=True, text=True).stdout


def names_used(binary: Path) -> set[str]:
    """The C functions, constants & classes it imports, and Objective-C methods it calls."""
    imports = run("xcrun", "nm", "-u", str(binary)).split()
    methods = run("xcrun", "otool", "-v", "-s", "__TEXT", "__objc_methname", str(binary))
    return {*imports, *(line.split()[-1] for line in methods.splitlines() if line.split())}


def find_problems(archive: Path) -> list[str]:
    problems = []
    [app] = (archive / "Products/Applications").glob("*.app")
    info = plistlib.loads((app / "Info.plist").read_bytes())
    binary = app / info["CFBundleExecutable"]

    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        if not re.fullmatch(r"\d+(\.\d+){0,2}", info.get(key, "")):
            problems.append(f"{key} must be 1 to 3 numbers with dots, not {info.get(key)!r}")

    if int(info["DTPlatformVersion"].split(".")[0]) < MINIMUM_SDK:
        problems.append(f"built with the iOS {info['DTPlatformVersion']} SDK; Apple needs {MINIMUM_SDK}+")

    for key in ("NSMicrophoneUsageDescription", "UILaunchScreen"):
        if key not in info:
            problems.append(f"Info.plist has no {key}")

    if 2 in info["UIDeviceFamily"]:  # iPad
        orientations = info.get("UISupportedInterfaceOrientations~ipad", [])
        if missing := ORIENTATIONS - set(orientations):
            problems.append(f"iPad orientations are missing {sorted(missing)}")

    if "CFBundleIconName" not in info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}):
        problems.append("the app has no icon")

    architectures = run("xcrun", "lipo", "-archs", str(binary)).split()
    if architectures != ["arm64"]:
        problems.append(f"built for {architectures}, not just arm64")

    manifest_path = app / "PrivacyInfo.xcprivacy"
    reasons = {}
    if manifest_path.exists():
        manifest = plistlib.loads(manifest_path.read_bytes())
        reasons = {
            api["NSPrivacyAccessedAPIType"]: api["NSPrivacyAccessedAPITypeReasons"]
            for api in manifest["NSPrivacyAccessedAPITypes"]
        }
    else:
        problems.append("the app has no PrivacyInfo.xcprivacy")
    names = names_used(binary)
    for category, pattern in APIS_NEEDING_REASONS.items():
        used = sorted(name for name in names if re.fullmatch(pattern, name))
        if used and not reasons.get(category):
            problems.append(f"uses {', '.join(used)}, but PrivacyInfo.xcprivacy has no reason for {category}")

    if "ITSAppUsesNonExemptEncryption" not in info:
        print(
            "::warning::Info.plist has no ITSAppUsesNonExemptEncryption, so someone has to answer "
            "App Store Connect's encryption questions before testers can get each build"
        )
    return problems


if __name__ == "__main__":
    found = find_problems(Path(sys.argv[1]))
    for problem in found:
        print(f"::error::{problem}")
    if found:
        sys.exit(1)
    print("No problems found")
