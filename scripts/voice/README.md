# Building Chota

Run `./build.sh` from the repository root. The app is staged at
`build/stage.noindex/Chota.app`. See [the main README](../../README.md)
for requirements and [third-party notices](../../THIRD_PARTY_NOTICES.md)
for the optional face-unlock build.

`scripts/voice/check-upstreams.py` checks the pinned upstreams.
`scripts/voice/build-candidate.sh` builds and verifies a candidate with
supported version bumps. Audio-capture and UI changes are reviewed before
they are integrated. In the app, **Chota updates** checks the Chota release feed.

Use `scripts/voice/verify-bundle.sh <bundle>` to verify the signature,
bundled speech engine and Codex tool definitions.
