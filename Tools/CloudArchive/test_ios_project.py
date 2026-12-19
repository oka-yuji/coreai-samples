import hashlib
import json
import plistlib
import re
import struct
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PBXPROJ = ROOT / "CoreAISamples.xcodeproj" / "project.pbxproj"
ICON_SET = ROOT / "CoreAISamples" / "iOS" / "Assets.xcassets" / "AppIcon.appiconset"
APPROVED_ICON_SHA256 = "ca1e310ed642b5d32c88b67cbeb54ed702a22d3266753f31656b63454829675b"
IPAD = [
    "UIInterfaceOrientationPortrait",
    "UIInterfaceOrientationPortraitUpsideDown",
    "UIInterfaceOrientationLandscapeLeft",
    "UIInterfaceOrientationLandscapeRight",
]
IPHONE = ["UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"]
PERMISSIONS = ("NSCameraUsageDescription", "NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription")


def unquote(value):
    if len(value) >= 2 and value[0] == value[-1] == '"':
        return value[1:-1].replace('\\"', '"')
    return value


def spec_settings(target):
    lines = (ROOT / "project.yml").read_text(encoding="utf-8").splitlines()
    base = lines.index("      base:", lines.index("  " + target + ":"))
    settings = {}
    for line in lines[base + 1:]:
        if not line.startswith("        "):
            break
        key, value = line.strip().split(": ", 1)
        settings[key] = unquote(value)
    return settings


def ios_configurations():
    text = PBXPROJ.read_text(encoding="utf-8")
    configurations = []
    for block in re.findall(r"buildSettings = \{\n(.*?)\n\t\t\t\};", text, re.S):
        settings = {}
        for key, value in re.findall(r"^\t\t\t\t(\S+) = (.*);$", block, re.M):
            settings[key] = unquote(value)
        if settings.get("PRODUCT_BUNDLE_IDENTIFIER") == "com.coreai-samples.DemoApp.ios":
            configurations.append(settings)
    return configurations


def resource_files(target):
    text = PBXPROJ.read_text(encoding="utf-8")
    phases = re.search(
        r"\t\t[0-9A-F]{24} /\* %s \*/ = \{\n\t\t\tisa = PBXNativeTarget;.*?buildPhases = \((.*?)\);" % re.escape(target),
        text,
        re.S,
    ).group(1)
    phase = re.search(r"([0-9A-F]{24}) /\* Resources \*/", phases).group(1)
    files = re.search(r"\t\t%s /\* Resources \*/ = \{.*?files = \((.*?)\);" % phase, text, re.S).group(1)
    return re.findall(r"[0-9A-F]{24}", files)


def png_chunks(data):
    position = 8
    while position < len(data):
        length, kind = struct.unpack(">I4s", data[position:position + 8])
        yield kind, data[position + 8:position + 8 + length]
        position += 12 + length


class IOSProjectTests(unittest.TestCase):
    def test_info_plist_reads_versions_and_encryption_from_the_project(self):
        info = plistlib.loads((ROOT / "Config" / "Info-iOS.plist").read_bytes())
        self.assertEqual(info["CFBundleIdentifier"], "$(PRODUCT_BUNDLE_IDENTIFIER)")
        self.assertEqual(info["CFBundleShortVersionString"], "$(MARKETING_VERSION)")
        self.assertEqual(info["CFBundleVersion"], "$(CURRENT_PROJECT_VERSION)")
        self.assertIs(info["ITSAppUsesNonExemptEncryption"], False)
        self.assertIs(info["UIFileSharingEnabled"], True)

    def test_ios_configurations_follow_the_project_spec(self):
        spec = spec_settings("CoreAISamples-iOS")
        configurations = ios_configurations()
        self.assertEqual(len(configurations), 2)
        for settings in configurations:
            for key, value in spec.items():
                self.assertEqual(settings.get(key), value, key)
            self.assertEqual(settings["CURRENT_PROJECT_VERSION"], "$(COREAI_IOS_BUILD_NUMBER:default=1)")
            self.assertEqual(settings["MARKETING_VERSION"], "1.0")
            self.assertEqual(settings["TARGETED_DEVICE_FAMILY"], "1,2")
            self.assertEqual(settings["INFOPLIST_KEY_CFBundleDisplayName"], "Core AI Tools")
            self.assertEqual(settings["INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad"].split(), IPAD)
            self.assertEqual(settings["INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone"].split(), IPHONE)
            self.assertEqual(settings["INFOPLIST_FILE"], "Config/Info-iOS.plist")
            self.assertEqual(settings["CODE_SIGN_ENTITLEMENTS"], "Config/CoreAISamples-iOS.entitlements")
            self.assertEqual(settings["ASSETCATALOG_COMPILER_APPICON_NAME"], "AppIcon")
            for key in PERMISSIONS:
                self.assertTrue(settings["INFOPLIST_KEY_" + key], key)
        self.assertNotIn("DEVELOPMENT_TEAM", PBXPROJ.read_text(encoding="utf-8"))
        self.assertNotIn("DEVELOPMENT_TEAM", (ROOT / "project.yml").read_text(encoding="utf-8"))

    def test_app_icon_is_the_approved_opaque_artwork_for_the_ios_app_only(self):
        icon = (ICON_SET / "AppIcon.png").read_bytes()
        self.assertEqual(hashlib.sha256(icon).hexdigest(), APPROVED_ICON_SHA256)
        self.assertEqual(icon[:8], b"\x89PNG\r\n\x1a\n")
        chunks = list(png_chunks(icon))
        self.assertEqual(chunks[0][0], b"IHDR")
        self.assertEqual(struct.unpack(">IIBB", chunks[0][1][:10]), (1024, 1024, 8, 2))
        self.assertNotIn(b"tRNS", [kind for kind, _ in chunks])
        images = json.loads((ICON_SET / "Contents.json").read_text(encoding="utf-8"))["images"]
        self.assertEqual(images, [{"filename": "AppIcon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}])
        text = PBXPROJ.read_text(encoding="utf-8")
        catalog = re.findall(r"([0-9A-F]{24}) /\* Assets\.xcassets \*/ = \{isa = PBXFileReference;", text)
        self.assertEqual(len(catalog), 1)
        build_files = re.findall(r"([0-9A-F]{24}) /\* Assets\.xcassets in Resources \*/ = \{isa = PBXBuildFile; fileRef = %s " % catalog[0], text)
        self.assertEqual(len(build_files), 1)
        self.assertEqual(resource_files("CoreAISamples-iOS").count(build_files[0]), 1)
        self.assertNotIn(build_files[0], resource_files("CoreAISamples"))
        self.assertIn("          - iOS/Assets.xcassets", (ROOT / "project.yml").read_text(encoding="utf-8").splitlines())

    def test_display_name_is_localized_and_permissions_remain(self):
        strings = json.loads((ROOT / "CoreAISamples" / "Resources" / "InfoPlist.xcstrings").read_text(encoding="utf-8"))["strings"]
        names = {language: entry["stringUnit"]["value"] for language, entry in strings["CFBundleDisplayName"]["localizations"].items()}
        self.assertEqual(names, {"en": "Core AI Tools", "ja": "Core AI Tools"})
        for key in PERMISSIONS:
            values = {language: entry["stringUnit"]["value"] for language, entry in strings[key]["localizations"].items()}
            self.assertEqual(sorted(values), ["en", "ja"], key)
            self.assertTrue(all(values.values()), key)

    def test_local_builds_stay_unsigned_without_a_team(self):
        signing = (ROOT / "Config" / "Signing.xcconfig").read_text(encoding="utf-8").splitlines()
        self.assertLess(signing.index("CODE_SIGNING_ALLOWED[sdk=iphoneos*] = NO"), signing.index('#include? "Local.xcconfig"'))
        self.assertIn("Config/Local.xcconfig", (ROOT / ".gitignore").read_text(encoding="utf-8").splitlines())
        entitlements = plistlib.loads((ROOT / "Config" / "CoreAISamples-iOS.entitlements").read_bytes())
        self.assertEqual(entitlements, {"com.apple.developer.kernel.increased-memory-limit": True})


if __name__ == "__main__":
    unittest.main()
