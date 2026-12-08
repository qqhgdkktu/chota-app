# Third-party notices

Chota is a modified GPL-3.0-or-later application. The original source includes copyright © 2026 Vorssaint and contributors. See the [upstream source at v3.4.6](https://github.com/vorssaint/vorssaint-utils/tree/v3.4.6), [trademark notice](https://github.com/vorssaint/vorssaint-utils/blob/v3.4.6/TRADEMARKS.md), and the license headers in [Sources](Sources). Chota has its own icon, identity and release page.

- [Handy](https://github.com/cjpais/Handy) supplies the bundled speech executable under the MIT license. Speech weights have their own model-card licenses. The engine and bundled model revisions are recorded in [the component lock](scripts/voice/upstreams.json).
- Meeting audio capture adapts code from [Whytap](https://github.com/AbsoluteMode/whytap) (MIT). Its copyright and license are preserved in [MeetingAudioCapture.swift](Sources/Vorssaint/VoiceSuite/MeetingAudioCapture.swift).
- [RecognizeMe](https://github.com/RyouDYFZ/RecognizeMe) provides the optional face-unlock helper. Its code, weights and assets have [separate terms](https://github.com/RyouDYFZ/RecognizeMe/blob/v1.3.1/LICENSES.md). The default build skips the helper. For personal, non-commercial evaluation, a local build can fetch the helper with `CHOTA_ENABLE_FACE=1 ./build.sh`. This requires Xcode and Git LFS. Do not redistribute that bundle without the relevant permissions.
- Other vendored components carry their notices alongside their source or resources.
