# FloatChat

Tiny floating Gemini chat panel for macOS. Option+Space toggles it. It is a non-activating
panel, so the app you are working in keeps focus (its window stays "active").

- Streams replies from the Gemini API, short answers by default (edit `~/FloatChat/prompt.txt`).
- Buttons: send, full-screen screenshot, active-window screenshot (sent as the prompt).
- Enter sends, Shift+Enter newline, Esc hides, `/clear` resets.
- Model fallback chain with retries; override primary model in `~/FloatChat/model.txt`.

## Setup
1. Create a key at https://aistudio.google.com/apikey
2. Store it in Keychain: `security add-generic-password -a "$USER" -s floatchat-gemini -w`
3. `./build.sh && open ~/Applications/FloatChat.app`
4. Screenshots need Screen Recording permission (System Settings > Privacy & Security).

The key is never stored in this repo.
