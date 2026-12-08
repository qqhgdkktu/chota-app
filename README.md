# Chota

**Speak into any app. Get a transcript from a call. Translate without leaving your menu bar.**

Chota is an open-source macOS app for dictation, meeting recording, and offline translation. Speech recognition and translation run on your Mac. Open it from the waveform in the menu bar, or put the tools you use most in Dynamic Island.

[Русская версия](README.ru.md)

## What you can do

| Task | Getting started |
| --- | --- |
| Dictate into a text field | Press **Control–Option–Space** once to start and again to finish. Change the shortcut or switch to hold mode in **Settings → Dictation**. Enable Accessibility for automatic paste. |
| Record a meeting | Open **Settings → Meetings**. Record your microphone and the Mac's audio on separate tracks, then get a local Markdown transcript. |
| Translate text | Open **Translator** from the menu bar or Dynamic Island. Pick two languages, translate, and copy. Download a language pack once to use it offline. |
| Change speech models | Open **Settings → Speech models**. Download one from the catalog or import a compatible GGUF or Whisper GGML file. |
| Keep your Mac awake | Start a timer from Dynamic Island, see the remaining time, and add time from the same panel. |
| Use meetings from Codex | Copy the connection command from **Settings → Meetings** to start and stop recording or read saved transcripts from Codex. |

The first-run guide works in English and Russian. Try a short dictation there to see how speech becomes text before setting up anything else.

## Build and run

Requires an Apple Silicon Mac with macOS 15 or later, the macOS 26.4 SDK or newer, and Python 3. The first build downloads the pinned speech engine and model.

```sh
git clone https://github.com/qqhgdkktu/chota-app.git
cd chota-app
./build.sh
open build/stage.noindex/Chota.app
```

The standard build includes dictation, meetings, translation, and Dynamic Island. Face unlock is an optional personal-use build because its model weights and visual assets have separate terms. See [third-party notices](THIRD_PARTY_NOTICES.md).

```sh
./build.sh --test
scripts/voice/verify-bundle.sh build/stage.noindex/Chota.app
```

## Privacy and permissions

Dictation and meeting transcription use local speech models. Online requests in those workflows download the models you choose. Apple Translation downloads language packs. Chota asks for microphone access when you record, system audio access when you capture a call, and Accessibility if you want to paste into other apps.

Recordings and transcripts stay in the local recordings folder unless you share them yourself. For problems or ideas, [open an issue](https://github.com/qqhgdkktu/chota-app/issues).

Source licensed under [GPL-3.0-or-later](LICENSE), with [separate notices for bundled components](THIRD_PARTY_NOTICES.md).
