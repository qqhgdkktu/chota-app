#!/bin/bash
set -euo pipefail

app="$1"
identity="${2:--}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
versions="${VOICE_UPSTREAM_LOCK:-$root/scripts/voice/upstreams.json}"
build="$root/.build/voice"
helpers="$app/Contents/Helpers"
resources="$app/Contents/Resources"
login_items="$app/Contents/Library/LoginItems"
mkdir -p "$build" "$helpers" "$resources" "$login_items"

field() {
    python3 -c '
import json, sys
with open(sys.argv[1]) as file:
    settings = json.load(file)
key, field = sys.argv[2:]
print(settings["model"][field] if key == "model" else next(row[field] for row in settings["components"] if row["id"] == key))
' "$versions" "$1" "$2"
}

handy_tag="$(field handy version)"
handy_version="${handy_tag#v}"
handy_repository="$(field handy repository)"
scratch="$(mktemp -d)"
mount="$scratch/mount"
mounted=0
cleanup() {
    if [[ "$mounted" = 1 ]]; then hdiutil detach "$mount" -quiet || true; fi
    rm -rf "$scratch"
}
trap cleanup EXIT
bundle="/Applications/Handy.app"
valid_handy() {
    [[ -f "$1/Contents/Info.plist" ]] &&
    [[ "$(plutil -extract CFBundleShortVersionString raw "$1/Contents/Info.plist")" == "$handy_version" ]] &&
    codesign --verify --deep --strict -R='anchor apple generic and identifier "com.pais.handy" and certificate leaf[subject.OU] = "UWFLB4GC25"' "$1"
}
if ! valid_handy "$bundle"; then
    echo "▸ Fetching Handy $handy_tag"
    curl -fsSL --retry 2 "https://api.github.com/repos/$handy_repository/releases/tags/$handy_tag" -o "$scratch/release.json"
    asset="$(python3 -c '
import json, sys
with open(sys.argv[1]) as file:
    assets = json.load(file)["assets"]
for asset in assets:
    name = asset["name"].lower()
    if name.endswith(".dmg") and any(keyword in name for keyword in ("aarch64", "arm64", "apple-silicon")):
        print(asset["browser_download_url"]); break
else:
    raise SystemExit("No Apple Silicon Handy DMG in release")
' "$scratch/release.json")"
    dmg="$build/Handy-$handy_tag.dmg"
    if [[ ! -s "$dmg" ]]; then
        curl -fsSL --retry 2 "$asset" -o "$scratch/handy.dmg"
        mv "$scratch/handy.dmg" "$dmg"
    fi
    hdiutil attach "$dmg" -mountpoint "$mount" -nobrowse -readonly -quiet
    mounted=1
    bundle="$mount/Handy.app"
    valid_handy "$bundle"
fi
cp "$bundle/Contents/MacOS/handy" "$helpers/handy"
codesign --force --sign "$identity" --identifier dev.mikita.vorssaint-voice.handy "$helpers/handy"
handy_help="$("$helpers/handy" --help)"
if [[ "$handy_help" != *--transcribe-file* ]]; then
    echo "This release of Handy does not expose --transcribe-file." >&2
    exit 1
fi

model_repository="$(field model repository)"
model_revision="$(field model revision)"
model_file="$(field model file)"
model_sha="$(field model sha256)"
relative_model="hub/models--${model_repository//\//--}/snapshots/$model_revision/$model_file"
model_source="$HOME/.cache/huggingface/$relative_model"
if [[ ! -r "$model_source" ]]; then
    model_source="$build/$model_revision-$model_file"
    if [[ ! -s "$model_source" ]]; then
        curl -fsSL --retry 2 "https://huggingface.co/$model_repository/resolve/$model_revision/$model_file" -o "$scratch/model.gguf"
        printf '%s  %s\n' "$model_sha" "$scratch/model.gguf" | shasum -c -
        mv "$scratch/model.gguf" "$model_source"
    fi
fi
printf '%s  %s\n' "$model_sha" "$model_source" | shasum -c -
model_destination="$resources/VoiceModels/$relative_model"
mkdir -p "$(dirname "$model_destination")"
cp -L "$model_source" "$model_destination"

xcrun swiftc -O -target arm64-apple-macosx14.0 \
    "$root/Sources/Vorssaint/VoiceSuite/VoiceIPC.swift" \
    "$root/scripts/voice/VoiceCodex.swift" -o "$helpers/voice-codex"
codesign --force --sign "$identity" --identifier dev.mikita.vorssaint-voice.mcp "$helpers/voice-codex"

if [[ "${CHOTA_ENABLE_FACE:-0}" == 1 ]]; then
    recognize_tag="$(field recognizeme version)"
    face_destination="$login_items/Chota Face Unlock.app"
    if [[ -n "${VOICE_FACE_BUILD:-}" ]]; then
        codesign --verify --deep --strict "$VOICE_FACE_BUILD"
        [[ "$(plutil -extract CFBundleShortVersionString raw "$VOICE_FACE_BUILD/Contents/Info.plist")" == "${recognize_tag#v}" ]]
        [[ "$(plutil -extract CFBundleIdentifier raw "$VOICE_FACE_BUILD/Contents/Info.plist")" == dev.mikita.vorssaint-voice.recognizeme ]]
        ditto --noextattr --noqtn "$VOICE_FACE_BUILD" "$face_destination"
        if [[ "$identity" != "-" ]]; then
            sparkle="$face_destination/Contents/Frameworks/Sparkle.framework/Versions/B"
            for code in "$sparkle"/XPCServices/*.xpc "$sparkle/Updater.app" "$sparkle/Autoupdate" "$sparkle"; do
                [[ ! -e "$code" ]] || codesign --force --preserve-metadata=entitlements --sign "$identity" "$code"
            done
            codesign --force --preserve-metadata=entitlements --sign "$identity" "$face_destination"
        fi
    else
        python3 "$root/scripts/voice/build-recognizeme.py" --tag "$recognize_tag" --output "$face_destination" --identity "$identity"
    fi
    codesign --verify --deep --strict "$face_destination"
fi

cp "$versions" "$resources/VoiceUpstreams.json"
notice="$resources/VoiceNotices"
mkdir -p "$notice"
cp "$root/LICENSE" "$notice/Vorssaint.txt"
for spec in "$handy_repository/$handy_tag/ LICENSE-Handy.txt" "$(field whytap repository)/$(field whytap version)/ LICENSE-Whytap.txt"; do
    read -r source name <<< "$spec"
    if [[ ! -s "$build/$name" ]]; then
        curl -fsSL --retry 2 "https://raw.githubusercontent.com/${source}LICENSE" -o "$scratch/$name"
        cp "$scratch/$name" "$build/$name"
    fi
    cp "$build/$name" "$notice/$name"
done
cp "$root/scripts/voice/NOTICE.txt" "$notice/README.txt"
