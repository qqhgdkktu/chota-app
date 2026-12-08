#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
mkdir -p .build/voice/candidates
candidate="$(mktemp -d "$root/.build/voice/candidates/release.XXXXXX")"
scripts/voice/check-upstreams.py --candidate "$candidate/upstreams.json" > "$candidate/release-check.json"
export VOICE_UPSTREAM_LOCK="$candidate/upstreams.json"
./build.sh --voice 2>&1 | tee "$candidate/build.log"
app="$candidate/Chota.app"
ditto --noextattr --noqtn 'build/stage.noindex/Chota.app' "$app"
scripts/voice/verify-bundle.sh "$app" | tee "$candidate/verification.log"
printf '\nVerified candidate: %s\n' "$app"
