# Dictate

Voice dictation for [DankMaterialShell](https://github.com/AvengeMedia/DankMaterialShell).
Press a key, speak, press it again, and your words are typed wherever your cursor is.

Transcription runs **locally** with whisper.cpp by default, so your voice never leaves your computer.
faster-whisper and any OpenAI-compatible cloud API (Groq, OpenAI) are optional.

```
keybind / bar pill → pw-record (16 kHz mono) → whisper.cpp → wtype types the text
```

## Install

1. Install the tools.

   **Ubuntu / Debian** (tested package names on Ubuntu 24.04). whisper.cpp isn't packaged, so build it once
   (takes a few minutes):

   ```sh
   sudo apt install pipewire-bin wtype build-essential cmake git curl
   git clone --depth 1 https://github.com/ggml-org/whisper.cpp ~/whisper.cpp
   cd ~/whisper.cpp
   cmake -B build -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF
   cmake --build build -j"$(nproc)" --target whisper-cli
   sudo install build/bin/whisper-cli /usr/local/bin/
   ```

   **Arch**:

   ```sh
   sudo pacman -S pipewire wtype
   paru -S whisper.cpp
   ```

2. Install the plugin:

   ```sh
   git clone https://github.com/mohitraghav1318/dms-dictate ~/.config/dms/plugins/dictate
   ```

   Older DMS versions use `~/.config/DankMaterialShell/plugins/` instead; use whichever folder exists.
   Then enable **Dictate** in DMS Settings → Plugins, and add the **Dictate** widget to your bar if you
   want the mic indicator.

3. Download a model (about 150 MB for `base.en`):

   ```sh
   ~/.config/dms/plugins/dictate/dictate.sh download-model base.en
   ```

   `tiny.en` is fastest, `small` handles other languages, `large-v3-turbo` is most accurate.
   Models are saved in `~/.local/share/dms-dictate/models/`.

4. Pick a shortcut in DMS Settings → Plugins → Dictate → **Keyboard shortcut** and click **Apply shortcut**
   (default `Mod+Shift+D`). It is saved through DMS's own keybinds, into `~/.config/niri/dms/binds.kdl`,
   and appears in Settings → Keybinds. niri reads that file only if your `config.kdl` contains
   `include "dms/binds.kdl"`; the settings page tells you if that line is missing.

   Prefer editing niri yourself? Add this to `~/.config/niri/config.kdl` instead:

   ```kdl
   binds {
       Mod+Shift+D { spawn "dms" "ipc" "call" "dictate" "toggle"; }
   }
   ```

Check your setup any time with `dictate.sh check`.

## Use

| Action | How |
|---|---|
| Start / stop and type | your keybind, or left-click the bar mic |
| Throw away a recording | right-click the bar mic, or `dms ipc call dictate cancel` |
| Current state | `dms ipc call dictate status` |
| Last transcript | `dms ipc call dictate last` |

A small indicator at the bottom of the screen shows **Listening…** with a timer, then **Transcribing…**.
You can turn it off in the settings. The bar mic also turns red while recording and spins while transcribing. Recording stops by itself after
two minutes (configurable).

## Settings

In DMS Settings → Plugins → Dictate:

- **Transcription**: whisper.cpp, faster-whisper (`whisper-ctranslate2`), or a cloud API.
- **Local model** and **Language** (`auto`, `en`, `hi`, …; `.en` models are English only).
- **Type while I speak**: types each phrase when you pause, instead of everything at the end. Needs `python3`.
  Text goes to whichever window is focused, so stay in the same one while you talk.
- **Custom words**: names and terms to spell correctly, separated by commas, e.g. `niri, Next.js, TypeScript`.
  They are given to the model as a hint. If a word still comes out wrong, write `wrong=Right`
  (e.g. `superbase=Supabase`) to always correct it. With the cloud option, this list is sent to the API too.
- **How to insert the text**: type with wtype, type with ydotool, paste via the clipboard, or only copy.
- **Cloud API URL, model and key**. The key is stored in plain text in your DMS settings;
  to avoid that, leave it empty and export `DICTATE_API_KEY` in your session instead.

## Without DMS

`dictate.sh` works on its own and reads its options from environment variables
(`DICTATE_BACKEND`, `DICTATE_MODEL`, `DICTATE_LANGUAGE`, `DICTATE_WORDS`, `DICTATE_TYPER`, …; see the top of the script):

```kdl
Mod+Shift+D { spawn "~/.config/dms/plugins/dictate/dictate.sh" "toggle"; }
```

## Troubleshooting

- **Nothing is typed**: some apps ignore wtype; pick "Paste from clipboard"
  or ydotool. Run `dictate.sh check` to see missing tools.
- **Text is mangled with modifier keys**: raise `DICTATE_TYPE_DELAY_MS` (default 200 ms) so the
  keybind's keys are released before typing starts.
- **Shell logs**: `journalctl --user -u dms -f`.

## License

MIT
