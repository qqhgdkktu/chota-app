#!/usr/bin/env python3
"""Build a namespaced RecognizeMe login item for the optional Chota face-unlock build."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile

UPSTREAM = "https://github.com/RyouDYFZ/RecognizeMe.git"
HELPER_ID = "dev.mikita.vorssaint-voice.recognizeme"
ROOT = Path(__file__).resolve().parents[2]


def run(*arguments, **kwargs):
    subprocess.run(arguments, check=True, **kwargs)


def replace(text, old, new, filename):
    if text.count(old) != 1:
        raise SystemExit(f"RecognizeMe integration needs review: {filename}: expected one occurrence of {old!r}")
    return text.replace(old, new)


def localize_support_paths(path, text):
    return replace(text, '.appendingPathComponent("RecognizeMe", isDirectory: true)',
                   '.appendingPathComponent("VorssaintVoiceFace", isDirectory: true)', path.name)


def adapt_sources(root):
    for directory in ("RecognizeMe", "RecognizeMeShared"):
        for path in (root / directory).rglob("*.swift"):
            original = path.read_text()
            text = original.replace("ryo.RecognizeMe", HELPER_ID)
            if path.name in {"RecognizeMeSettingsStore.swift", "LockScreenSpaceManager.swift"}:
                text = localize_support_paths(path, text)
            if path.name == "RecognizeMeSettingsStore.swift":
                text = replace(text, 'URL(fileURLWithPath: "/Applications/RecognizeMe.app", isDirectory: true)',
                               "Bundle.main.bundleURL", path.name)
                start = text.index("    static func openPrefPaneInSystemSettings() -> Bool {")
                stop = text.index("\n    }", start)
                text = text[:start] + "    static func openPrefPaneInSystemSettings() -> Bool { false }" + text[stop + 6:]
            if path.name == "RecognizeMeCommandIPC.swift":
                text = replace(text, "Library/Caches/rm.sock", "Library/Caches/vvoiceface.sock", path.name)
                text = replace(text, '"/tmp/rm-', '"/tmp/vvoiceface-', path.name)
            if path.name == "RecognizeMeApp.swift":
                start = text.index("        // Start Sparkle 2 automatic updater")
                stop = text.index("        let launchedAsLoginItem", start)
                text = text[:start] + text[stop:]
                text = replace(text, "            updater.checkForUpdatesFromUser()",
                               "            self.openSetupWindowForCurrentReadiness()", path.name)
                text = replace(text, "        installDistributedIPCObservers()\n",
                               "", path.name)
                text = replace(text, "            await self.performVersionFinalizationIfNeeded(agent: agent)\n",
                               "", path.name)
                text = replace(text, "        // Guarantee strictly one active lock-screen unlock agent so two builds never race.",
                               '''        let standaloneIdentifier = "ryo.RecognizeMe"
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == standaloneIdentifier {
                Task { @MainActor in NSApp.terminate(nil) }
            }
        }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: standaloneIdentifier)
            .contains(where: { !$0.isTerminated }) else {
            NSApp.terminate(nil)
            return
        }

        // Keep one active instance of the bundled agent.''', path.name)
                for indent in (20, 24):
                    text = replace(text, "\n" + " " * indent + "self.openSetupWindow(stage: .enrollment)",
                                   "\n" + " " * indent + "self.openSetupWindowForCurrentReadiness()", path.name)
            if text != original:
                path.write_text(text)

    # Update checks and installation are owned by the outer app.
    info = root / "Packaging/RecognizeMe-Info.plist"
    config = plistlib.loads(info.read_bytes())
    for key in list(config):
        if key.startswith("SU"):
            config.pop(key)
    config["CFBundleName"] = "Chota"
    config["CFBundleDisplayName"] = "Chota"
    config["SUEnableAutomaticChecks"] = False
    config["SUAllowsAutomaticUpdates"] = False
    info.write_bytes(plistlib.dumps(config))
    strings = root / "RecognizeMe/InfoPlist.xcstrings"
    catalog = json.loads(strings.read_text())
    for key in ("CFBundleName", "CFBundleDisplayName"):
        for translation in catalog["strings"][key].get("localizations", {}).values():
            translation["stringUnit"]["value"] = "Chota"
    strings.write_text(json.dumps(catalog, ensure_ascii=False, indent=2))
    translations = root / "RecognizeMeShared/Localizable.xcstrings"
    translations.write_text(translations.read_text().replace("RecognizeMe", "Chota"))


def verify_lfs(checkout):
    for root in (checkout, checkout / "Models/AntiSpoofLiveness"):
        command = ["git", "lfs", "ls-files", "--long"]
        inventory = subprocess.check_output(command, cwd=root, text=True)
        if " - " in inventory:
            run("git", "-c", "lfs.activitytimeout=30", "lfs", "pull", cwd=root, timeout=300)
            inventory = subprocess.check_output(command, cwd=root, text=True)
        if not inventory.strip() or " - " in inventory:
            raise SystemExit(f"Missing RecognizeMe model weights in {root}")
        for line in inventory.splitlines():
            expected, _, name = line.split(maxsplit=2)
            digest = hashlib.sha256()
            with (root / name).open("rb") as model:
                for block in iter(lambda: model.read(1024 * 1024), b""):
                    digest.update(block)
            if digest.hexdigest() != expected:
                raise SystemExit(f"RecognizeMe model failed SHA-256 verification: {root / name}")


def package_helper(source, output, identity, entitlements):
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".voice-face-", dir=output.parent) as temp:
        staging = Path(temp) / output.name
        run("/usr/bin/ditto", "--norsrc", "--noextattr", str(source), str(staging))
        framework = staging / "Contents/Frameworks/Sparkle.framework/Versions/B"
        # Sign nested framework code separately before sealing the application.
        nested = [*framework.glob("XPCServices/*.xpc"), framework / "Updater.app",
                  framework / "Autoupdate", framework]
        for component in nested:
            run("/usr/bin/codesign", "--force", "--sign", identity, str(component))
        run("/usr/bin/codesign", "--force", "--sign", identity, "--entitlements", str(entitlements), str(staging))
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", str(staging))
        settings = plistlib.loads((staging / "Contents/Info.plist").read_bytes())
        if settings["CFBundleIdentifier"] != HELPER_ID or "SUFeedURL" in settings:
            raise SystemExit("Packaged helper has an invalid identity or unexpected updater feed")
        staging.rename(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", required=True, help="Pinned upstream release tag")
    parser.add_argument("--revision", help="Expected Git commit for the upstream tag")
    parser.add_argument("--output", required=True, type=Path, help="Path for the new nested RecognizeMe.app")
    parser.add_argument("--identity", default="-", help="codesign signing identity (- for ad hoc)")
    arguments = parser.parse_args()
    if not re.fullmatch(r"v\d+\.\d+\.\d+", arguments.tag):
        parser.error("Expected a release tag in v1.2.3 form")
    output = arguments.output.resolve()
    if output.exists():
        parser.error(f"Output already exists: {output}")

    cache = ROOT / ".build/voice/recognizeme"
    cache.mkdir(parents=True, exist_ok=True)
    checkout = cache / f"source-{arguments.tag}"
    git_env = dict(os.environ, GIT_LFS_SKIP_SMUDGE="1", GIT_TERMINAL_PROMPT="0")
    if not checkout.exists():
        with tempfile.TemporaryDirectory(prefix="upstream-", dir=cache) as temp:
            clone = Path(temp) / "source"
            run("git", "clone", "--single-branch", "--branch", arguments.tag, "--depth", "1",
                UPSTREAM, str(clone), env=git_env)
            clone.rename(checkout)
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=checkout, text=True).strip()
    tag = subprocess.check_output(["git", "rev-parse", f"{arguments.tag}^{{commit}}"], cwd=checkout, text=True).strip()
    if head != tag or (arguments.revision and head != arguments.revision):
        raise SystemExit(f"RecognizeMe checkout does not match the pinned release: {head}")
    run("git", "submodule", "update", "--init", "--depth", "1", cwd=checkout, env=git_env)
    verify_lfs(checkout)

    with tempfile.TemporaryDirectory(prefix="integration-", dir=cache) as temp:
        source = Path(temp) / "source"
        shutil.copytree(checkout, source, ignore=shutil.ignore_patterns(".git"))
        adapt_sources(source)
        derived = Path(temp) / "derived"
        run("xcodebuild", "-project", "RecognizeMe.xcodeproj", "-scheme", "RecognizeMe",
            "-configuration", "Release", "-destination", "platform=macOS",
            "-derivedDataPath", str(derived), "-clonedSourcePackagesDirPath", str(cache / "swift-packages"),
            "CODE_SIGNING_ALLOWED=NO", f"PRODUCT_BUNDLE_IDENTIFIER={HELPER_ID}",
            "INFOPLIST_KEY_CFBundleDisplayName=Chota", f"MARKETING_VERSION={arguments.tag[1:]}",
            "build", cwd=source)
        package_helper(derived / "Build/Products/Release/RecognizeMe.app", output, arguments.identity,
                       source / "RecognizeMe/RecognizeMe.entitlements")
    print(f"Built RecognizeMe {arguments.tag} ({head}) at {output}")


if __name__ == "__main__":
    main()
