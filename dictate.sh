#!/usr/bin/env bash
# dictate.sh: record from the microphone, transcribe, and type the text at the cursor.
#
# Subcommands:
#   start                 begin recording in the background
#   stop                  stop recording, transcribe, type the text, print it
#   toggle                start if idle, stop if recording
#   live                  type each phrase at a pause while a recording runs (after start)
#   finish                stop recording and let "live" type the rest
#   cancel                stop recording and throw the audio away
#   status                print idle or recording
#   transcribe <file>     print the transcript of an audio file
#   type <text>           type text at the cursor with the configured typer
#   download-model <name> fetch a whisper.cpp model (e.g. base.en) into the model folder
#   check                 report which tools and models are available
#   bind <key> [old-key]  make <key> (e.g. Mod+Shift+D) toggle dictation in niri, via DMS's keybinds file
#   unbind <key>          remove that niri keybind
#
# Every option comes from an environment variable, so the script works
# on its own (e.g. bound straight to a niri key) as well as from the plugin.

set -uo pipefail

# The shell may start without ~/.local/bin on PATH; look there too.
PATH="$PATH:$HOME/.local/bin"

BACKEND="${DICTATE_BACKEND:-whisper-cpp}"         # whisper-cpp | faster-whisper | openai
MODEL="${DICTATE_MODEL:-base.en}"                  # model name, or a path to a ggml .bin file
LANGUAGE="${DICTATE_LANGUAGE:-auto}"               # auto, en, de, hi, ...
TYPER="${DICTATE_TYPER:-wtype}"                    # wtype | ydotool | clipboard | none
COPY="${DICTATE_COPY:-0}"                          # 1 = also copy the transcript to the clipboard
TYPE_DELAY_MS="${DICTATE_TYPE_DELAY_MS:-200}"      # wait for keybind modifiers to be released
THREADS="${DICTATE_THREADS:-$(nproc 2>/dev/null || echo 4)}"
WORDS="${DICTATE_WORDS:-}"                          # custom words, e.g. "niri, Next.js, superbase=Supabase"
API_URL="${DICTATE_API_URL:-https://api.groq.com/openai/v1}"
API_KEY="${DICTATE_API_KEY:-}"
API_MODEL="${DICTATE_API_MODEL:-whisper-large-v3-turbo}"
MODEL_DIR="${DICTATE_MODEL_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/dms-dictate/models}"

RUN_DIR="${XDG_RUNTIME_DIR:-/tmp}/dms-dictate-$(id -u)"
PID_FILE="$RUN_DIR/recorder.pid"
WAV_FILE="$RUN_DIR/recording.wav"

die() { printf 'dictate: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# True while the process runs (a zombie waiting to be reaped counts as gone).
alive() {
    kill -0 "$1" 2>/dev/null || return 1
    [[ "$(awk '{print $3}' "/proc/$1/stat" 2>/dev/null)" != Z ]]
}

recorder_pid() {
    [[ -f "$PID_FILE" ]] || return 1
    local pid
    pid=$(<"$PID_FILE")
    [[ -n "$pid" ]] && alive "$pid" && { echo "$pid"; return 0; }
    rm -f "$PID_FILE"
    return 1
}

cmd_status() {
    if recorder_pid >/dev/null; then echo recording; else echo idle; fi
}

cmd_start() {
    mkdir -p "$RUN_DIR" && chmod 700 "$RUN_DIR"
    recorder_pid >/dev/null && die "already recording"
    rm -f "$WAV_FILE"
    if have pw-record; then
        setsid pw-record --rate 16000 --channels 1 --format s16 "$WAV_FILE" </dev/null >/dev/null 2>&1 &
    elif have arecord; then
        setsid arecord -q -f S16_LE -r 16000 -c 1 -t wav "$WAV_FILE" </dev/null >/dev/null 2>&1 &
    elif have ffmpeg; then
        setsid ffmpeg -loglevel quiet -f pulse -i default -ac 1 -ar 16000 -y "$WAV_FILE" </dev/null >/dev/null 2>&1 &
    else
        die "no recorder found: install pipewire (pw-record), alsa-utils (arecord) or ffmpeg"
    fi
    echo $! >"$PID_FILE"
    sleep 0.1
    recorder_pid >/dev/null || die "the recorder exited right away; check your microphone"
    echo recording
}

stop_recorder() {
    local pid
    pid=$(recorder_pid) || return 1
    # TERM, not INT: background jobs of a script start with SIGINT ignored.
    kill -TERM "$pid" 2>/dev/null
    for _ in $(seq 1 50); do
        alive "$pid" || break
        sleep 0.05
    done
    alive "$pid" && kill -KILL "$pid" 2>/dev/null
    rm -f "$PID_FILE"
    return 0
}

cmd_cancel() {
    stop_recorder
    rm -f "$WAV_FILE"
    echo idle
}

# Turn whisper's raw output into one clean line of text.
clean_text() {
    tr '\n' ' ' \
        | sed -E 's/\[[A-Z_ ]+\]//g; s/\((music|silence|blank audio)\)//gi; s/[[:space:]]+/ /g; s/^ //; s/ $//'
}

# Custom words as a hint for the model: "niri, superbase=Supabase" -> "niri, Supabase."
words_prompt() {
    printf '%s' "$WORDS" | tr '\n' ',' | awk -v RS=',' '
        { sub(/^[^=]*=/, ""); gsub(/^[ \t]+|[ \t]+$/, "") }
        $0 != "" && !seen[$0]++ { out = out (out == "" ? "" : ", ") $0 }
        END { if (out != "") print out "." }'
}

# Apply the "wrong=Right" custom words: whole words only, ignoring case.
# Also drops a transcript that is only the hint repeated back, which can happen on silence.
fix_words() {
    [[ -n "$WORDS" ]] || { cat; return; }
    DICTATE_FIX="$(printf '%s' "$WORDS" | tr '\n' ',')" DICTATE_HINT="$(words_prompt)" awk '
        function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
        function bare(s) { s = tolower(s); gsub(/[ \t.,]/, "", s); return s }
        function wordy(c) { return c ~ /[[:alnum:]_]/ }
        function swap(s, from, to,    low, f, out, i, n, before, after) {
            low = tolower(s); f = tolower(from); n = length(f); out = ""
            while ((i = index(low, f)) > 0) {
                before = i > 1 ? substr(s, i - 1, 1) : substr(out, length(out), 1)
                after = substr(s, i + n, 1)
                out = out substr(s, 1, i - 1) (wordy(before) || wordy(after) ? substr(s, i, n) : to)
                s = substr(s, i + n); low = substr(low, i + n)
            }
            return out s
        }
        {
            if (ENVIRON["DICTATE_HINT"] ~ /, / && bare($0) == bare(ENVIRON["DICTATE_HINT"])) { print ""; next }
            count = split(ENVIRON["DICTATE_FIX"], rule, ",")
            for (r = 1; r <= count; r++) {
                eq = index(rule[r], "=")
                if (!eq) continue
                from = trim(substr(rule[r], 1, eq - 1)); to = trim(substr(rule[r], eq + 1))
                if (from != "" && to != "") $0 = swap($0, from, to)
            }
            print
        }'
}

model_path() {
    if [[ -f "$MODEL" ]]; then echo "$MODEL"; else echo "$MODEL_DIR/ggml-$MODEL.bin"; fi
}

whisper_cpp_bin() {
    local b
    for b in "${DICTATE_WHISPER_BIN:-}" whisper-cli whisper-cpp whisper.cpp; do
        [[ -n "$b" ]] && have "$b" && { echo "$b"; return 0; }
    done
    return 1
}

# Fail with a short reason: the last lines a tool printed to its log.
die_with_log() {
    local what="$1" log="$2" reason
    reason=$(tr '\r' '\n' <"$log" | grep -v '^[[:space:]]*$' | tail -n 3)
    rm -f "$log"
    die "$what${reason:+: $reason}"
}

cmd_transcribe() {
    local file="${1:-}"
    [[ -f "$file" ]] || die "no audio file: $file"
    local hint hint_args=()
    hint=$(words_prompt)
    case "$BACKEND" in
    whisper-cpp)
        local bin model log text
        bin=$(whisper_cpp_bin) || die "whisper.cpp not found (looked for whisper-cli, whisper-cpp)"
        model=$(model_path)
        [[ -f "$model" ]] || die "model not found: $model (run: dictate.sh download-model $MODEL)"
        [[ -n "$hint" ]] && hint_args=(--prompt "$hint")
        log=$(mktemp)
        text=$("$bin" -m "$model" -f "$file" -l "$LANGUAGE" -t "$THREADS" -nt -np "${hint_args[@]}" 2>"$log") \
            || die_with_log "whisper.cpp failed" "$log"
        rm -f "$log"
        printf '%s\n' "$text" | clean_text
        ;;
    faster-whisper)
        have whisper-ctranslate2 || die "whisper-ctranslate2 not found (pip install whisper-ctranslate2)"
        local out log lang_args=()
        out=$(mktemp -d)
        log=$(mktemp)
        [[ "$LANGUAGE" != auto ]] && lang_args=(--language "$LANGUAGE")
        [[ -n "$hint" ]] && hint_args=(--initial_prompt "$hint")
        whisper-ctranslate2 "$file" --model "$MODEL" "${lang_args[@]}" "${hint_args[@]}" \
            --output_format txt --output_dir "$out" >"$log" 2>&1 \
            || { rm -rf "$out"; die_with_log "faster-whisper failed" "$log"; }
        cat "$out"/*.txt 2>/dev/null | clean_text
        rm -rf "$out" "$log"
        ;;
    openai)
        have curl || die "curl not found"
        [[ -n "$API_KEY" ]] || die "no API key set for the cloud backend"
        local lang_args=() text
        [[ "$LANGUAGE" != auto ]] && lang_args=(--form-string "language=$LANGUAGE")
        [[ -n "$hint" ]] && hint_args=(--form-string "prompt=$hint")
        # On an HTTP error the reply explains why (bad key, limit reached), so show it.
        text=$(curl -sS --fail-with-body "$API_URL/audio/transcriptions" \
            -H "Authorization: Bearer $API_KEY" \
            -F "file=@$file" \
            --form-string "model=$API_MODEL" \
            --form-string "response_format=text" \
            "${lang_args[@]}" "${hint_args[@]}") \
            || die "cloud transcription failed${text:+: $(sed -nE 's/.*"message"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)".*/\1/p' <<<"$text" | head -n 1)}"
        printf '%s\n' "$text" | clean_text
        ;;
    *) die "unknown backend: $BACKEND" ;;
    esac
}

# Prefer DMS's built-in clipboard commands; fall back to wl-clipboard/wtype.
copy_text() {
    if have dms; then printf '%s' "$1" | dms cl copy >/dev/null 2>&1 && return 0; fi
    have wl-copy && printf '%s' "$1" | wl-copy && return 0
    die "cannot copy: neither dms nor wl-copy is available"
}

send_paste() {
    have dms && dms cl send-paste >/dev/null 2>&1 && return 0
    have wtype && wtype -M ctrl -k v -m ctrl && return 0
    die "cannot paste: needs dms cl send-paste or wtype"
}

cmd_type() {
    local text="$*"
    [[ -n "$text" ]] || return 0
    if [[ "$COPY" == 1 || "$TYPER" == clipboard || "$TYPER" == none ]]; then
        copy_text "$text"
    fi
    sleep "$(awk "BEGIN{print $TYPE_DELAY_MS/1000}")"
    case "$TYPER" in
    wtype) have wtype || die "wtype not found"; printf '%s' "$text" | wtype - ;;
    ydotool) have ydotool || die "ydotool not found"; ydotool type -- "$text" ;;
    clipboard) send_paste ;;
    none) ;;
    *) die "unknown typer: $TYPER" ;;
    esac
}

cmd_stop() {
    stop_recorder || die "not recording"
    [[ -s "$WAV_FILE" ]] || die "nothing was recorded"
    local text
    text=$(cmd_transcribe "$WAV_FILE" | fix_words) || { rm -f "$WAV_FILE"; exit 1; }
    rm -f "$WAV_FILE"
    [[ -n "$text" ]] || { echo ""; exit 0; }
    cmd_type "$text" || exit 1
    printf '%s\n' "$text"
}

# Follow the running recording and type phrase by phrase; prints the whole text at the end.
cmd_live() {
    have python3 || { cmd_cancel >/dev/null; die "typing while you speak needs python3"; }
    local pid="" code
    pid=$(recorder_pid)
    python3 "$(dirname "$(readlink -f "$0")")/live.py" "$0" "$WAV_FILE" "$PID_FILE"
    code=$?
    # After an error, stop our own recorder, but never one started since.
    [[ $code -ne 0 && -n "$pid" && "$(recorder_pid)" == "$pid" ]] && cmd_cancel >/dev/null
    exit "$code"
}

cmd_download_model() {
    local name="${1:-$MODEL}"
    mkdir -p "$MODEL_DIR"
    local dest="$MODEL_DIR/ggml-$name.bin"
    [[ -f "$dest" ]] && { echo "$dest"; return 0; }
    local url="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-$name.bin"
    echo "Downloading $name (this can take a while)..." >&2
    # curl first: "dms dl" gives up after 10 seconds unless told otherwise.
    if have curl; then
        curl -fL --progress-bar -o "$dest.part" "$url"
    elif have dms; then
        dms dl "$url" --timeout 7200 -o "$dest.part" >/dev/null
    else
        die "needs dms or curl to download"
    fi || { rm -f "$dest.part"; die "download failed for model $name"; }
    [[ -s "$dest.part" ]] || { rm -f "$dest.part"; die "download failed for model $name"; }
    mv "$dest.part" "$dest"
    echo "$dest"
}

cmd_check() {
    local t
    for t in dms pw-record arecord whisper-cli whisper-cpp whisper-ctranslate2 wtype ydotool curl python3; do
        if have "$t"; then printf 'ok      %s\n' "$t"; else printf 'missing %s\n' "$t"; fi
    done
    printf 'backend %s\n' "$BACKEND"
    if [[ "$BACKEND" == whisper-cpp ]]; then
        local m; m=$(model_path)
        if [[ -f "$m" ]]; then printf 'ok      model %s\n' "$m"; else printf 'missing model %s\n' "$m"; fi
    fi
}

BIND_ACTION="spawn dms ipc call dictate toggle"

# DMS writes its binds to ~/.config/niri/dms/binds.kdl; niri only reads that file
# if some config file includes it, so check for that too.
niri_includes_dms_binds() {
    local dir="${XDG_CONFIG_HOME:-$HOME/.config}/niri"
    grep -rqsE '^[[:space:]]*include[[:space:]]+(optional=(true|#true)[[:space:]]+)?"[^"]*dms/binds\.kdl"' --include='*.kdl' "$dir"
}

cmd_bind() {
    local key="${1:-}" old="${2:-}"
    [[ -n "$key" ]] || die "usage: dictate.sh bind <key> [old-key]"
    have dms || die "the dms command was not found"
    local args=(keybinds set niri "$key" "$BIND_ACTION" --desc "Dictate: start or stop dictation")
    [[ -n "$old" && "$old" != "$key" ]] && args+=(--replace-key "$old")
    dms "${args[@]}" >/dev/null || die "DMS could not save the keybind $key"
    if ! niri_includes_dms_binds; then
        printf 'dictate: saved, but niri does not load DMS keybinds yet. Add this line to ~/.config/niri/config.kdl:\ninclude "dms/binds.kdl"\n' >&2
        exit 3
    fi
    echo "$key"
}

cmd_unbind() {
    local key="${1:-}"
    [[ -n "$key" ]] || die "usage: dictate.sh unbind <key>"
    have dms || die "the dms command was not found"
    dms keybinds remove niri "$key" >/dev/null || die "DMS could not remove the keybind $key"
}

case "${1:-}" in
start) cmd_start ;;
stop) cmd_stop ;;
toggle) if recorder_pid >/dev/null; then cmd_stop; else cmd_start; fi ;;
live) cmd_live ;;
finish) stop_recorder || die "not recording" ;;
cancel) cmd_cancel ;;
status) cmd_status ;;
transcribe) shift; cmd_transcribe "$@" | fix_words ;;
type) shift; cmd_type "$@" ;;
download-model) shift; cmd_download_model "$@" ;;
check) cmd_check ;;
bind) shift; cmd_bind "$@" ;;
unbind) shift; cmd_unbind "$@" ;;
*) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
