#!/bin/bash
set -euo pipefail

app="${1:?Pass the path to the standalone .app}"
contents="$app/Contents"
helpers="$contents/Helpers"
face="$contents/Library/LoginItems/Chota Face Unlock.app"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

codesign --verify --deep --strict "$app"
test "$(plutil -extract CFBundleIdentifier raw "$contents/Info.plist")" = dev.mikita.vorssaint-voice
plutil -extract NSMicrophoneUsageDescription raw "$contents/Info.plist" >/dev/null
plutil -extract NSAudioCaptureUsageDescription raw "$contents/Info.plist" >/dev/null

printf '%s\n' \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
    | "$helpers/voice-codex" mcp > "$scratch/mcp.jsonl"
python3 - "$scratch/mcp.jsonl" <<'PY'
import json, sys
with open(sys.argv[1]) as file:
    initialize, tools = map(json.loads, file)
assert initialize["result"]["serverInfo"]["name"] == "chota"
assert {t["name"] for t in tools["result"]["tools"]} == {
    "meeting_start", "meeting_stop", "meeting_status", "meeting_list", "meeting_read"
}
PY

cp "$helpers/handy" "$scratch/handy"
touch "$scratch/portable"
say -v Milena -o "$scratch/sample.aiff" 'Начни запись встречи. После звонка сохрани список задач.'
afconvert -f WAVE -d LEI16@16000 -c 1 "$scratch/sample.aiff" "$scratch/sample.wav"
env HF_HOME="$contents/Resources/VoiceModels" HF_HUB_OFFLINE=1 "$scratch/handy" \
    --model 'handy-computer/gigaam-v3-e2e-rnnt-gguf/gigaam-v3-e2e-rnnt-Q8_0.gguf' \
    --transcribe-file "$scratch/sample.wav" --json > "$scratch/asr.json"
python3 - "$scratch/asr.json" <<'PY'
import json, sys
with open(sys.argv[1]) as file:
    result = json.load(file)
assert result["text"] == "Начни запись встречи. После звонка сохрани список задач.", result
print(f'GigaAM: {result["audio_secs"]:.2f} с аудио, {result["transcribe_ms"][0]} мс, {result["text"]}')
PY
if [[ -d "$face" ]]; then
    test "$(plutil -extract CFBundleIdentifier raw "$face/Contents/Info.plist")" = dev.mikita.vorssaint-voice.recognizeme
    "$face/Contents/MacOS/RecognizeMe" --status > "$scratch/face.json"
python3 - "$scratch/face.json" <<'PY'
import json, sys
with open(sys.argv[1]) as file:
    result = json.load(file)
assert isinstance(result, dict)
print("RecognizeMe: ответил на статус без запуска камеры")
PY
fi
echo "Bundle smoke test passed."
