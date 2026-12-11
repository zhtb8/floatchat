# FloatChat

A tiny floating Gemini chat panel for macOS, opened with **Option+Space**.

It is a non-activating panel: it floats above your other windows and takes keystrokes when you
click it, but it never becomes the active app. The window you were working in (a spreadsheet, a
doc, a browser) keeps its focus, so copying and pasting between the two stays smooth. It runs as a
menu-bar-less background app with no Dock icon.

## Features

- Streams replies from the Gemini API. Answers are kept very short by default.
- Screenshot buttons: send your whole screen or just the active window as the prompt.
- Compact, translucent, always-on-top window you can drag and resize (it remembers its place).
- Enter sends, Shift+Enter adds a newline, Esc hides, `/clear` resets the conversation.
- Automatic retries with backoff and a model fallback chain. The model list is checked against the API at startup, and a request gives up after 45 seconds. Esc or the stop button cancels a pending request.
- Clear warnings (shown in italics with a ⚠) for a taken hotkey, missing Screen Recording permission, or API errors. Failure reasons (never your messages) are logged to `~/FloatChat/errors.log`.
- No browser and no web login: it talks to the API directly with your own key.

## Requirements

- macOS 13 or later
- Xcode Command Line Tools (`xcode-select --install`) to build
- A free Gemini API key from [Google AI Studio](https://aistudio.google.com/apikey)

## Setup

1. Store your API key in the Keychain (it is never written to this repo or to disk elsewhere):

   ```sh
   security add-generic-password -a "$USER" -s floatchat-gemini -w
   ```

2. Build and launch:

   ```sh
   ./build.sh
   open ~/Applications/FloatChat.app
   ```

3. Press **Option+Space**.

4. For the screenshot buttons, allow FloatChat under System Settings > Privacy & Security >
   Screen Recording.

### Start at login (optional)

Create `~/Library/LaunchAgents/local.floatchat.plist` that runs
`~/Applications/FloatChat.app/Contents/MacOS/FloatChat` with `RunAtLoad` and `KeepAlive` set to true (so it restarts if it crashes), then load it:

```sh
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.floatchat.plist
```

## Configuration

All optional, read each time you send a message:

| File | Purpose |
| --- | --- |
| `~/FloatChat/prompt.txt` | Replaces the built-in "answer as briefly as possible" instruction |
| `~/FloatChat/model.txt` | Primary model name (default `gemini-3.5-flash-lite`) |

If the primary model fails, the app tries `gemini-3.1-flash-lite`, `gemini-3.5-flash`, then
`gemini-flash-latest`. Model names change often; check the
[Gemini models list](https://ai.google.dev/gemini-api/docs/models) if a request returns 404.

## Limits and privacy

- The free API tier has per-minute and per-day request limits that vary by model. Check your
  AI Studio Rate Limit page. A Gemini app subscription does not raise API limits.
- On the free tier Google may use prompts and screenshots to improve its products. Do not send
  anything sensitive. Screenshots are scaled to 1600 px and sent only when you click a screenshot
  button.

## How it works

`main.swift` is a single-file AppKit app. It registers a global hotkey with Carbon
`RegisterEventHotKey` (no Accessibility permission needed), shows an `NSPanel` with the
`.nonactivatingPanel` style, and streams `streamGenerateContent` over server-sent events with
`URLSession`. Window screenshots use `CGWindowListCopyWindowInfo` and `screencapture`.

## License

MIT
