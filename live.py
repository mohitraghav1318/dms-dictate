#!/usr/bin/env python3
"""Type while you speak: follow the recording, cut it at pauses, type each phrase.

Started by `dictate.sh live` next to a running recorder. It ends by itself once the
recorder has stopped and the last phrase is typed. Standard library only.

usage: live.py <dictate.sh> <recording.wav> <recorder.pid>
"""
import array
import math
import os
import subprocess
import sys
import tempfile
import threading
import time
import wave

RATE = 16000
FRAME = RATE * 30 // 1000               # 30 ms
FRAME_BYTES = FRAME * 2
PAUSE = 20                              # frames of silence that end a phrase (0.6 s)
PRE_ROLL = 10                           # frames kept from before speech starts (0.3 s)
MIN_SPEECH = 8                          # fewer loud frames than this is a click or a cough
LONG = 400                              # after 12 s, a short pause is enough to cut
SHORT_PAUSE = 6
MAX_FRAMES = 830                        # 25 s: always cut, Whisper reads 30 s at a time
MIN_LEVEL = 60                          # never treat anything quieter than this as speech


def level(frame):
    samples = array.array("h", frame)
    if sys.byteorder == "big":
        samples.byteswap()
    mean = sum(samples) / len(samples)
    return math.sqrt(sum((s - mean) ** 2 for s in samples) / len(samples))


class Splitter:
    """Feed it 30 ms frames; it returns a phrase (bytes) whenever one is complete."""

    def __init__(self):
        self.recent = []                # last 3 s of levels, to follow the background noise
        self.frames = []
        self.loud = 0
        self.quiet = 0
        self.speaking = False

    def feed(self, frame):
        value = level(frame)
        self.recent.append(value)
        if len(self.recent) > 100:
            self.recent.pop(0)
        floor = sorted(self.recent)[len(self.recent) // 10]
        is_speech = value > max(MIN_LEVEL, min(floor * 3, 1500))

        self.frames.append(frame)
        if is_speech:
            self.speaking = True
            self.loud += 1
            self.quiet = 0
        else:
            self.quiet += 1
        if not self.speaking:
            del self.frames[:-PRE_ROLL]
            return None

        size = len(self.frames)
        if self.quiet >= PAUSE or (size >= LONG and self.quiet >= SHORT_PAUSE) or size >= MAX_FRAMES:
            return self.flush()
        return None

    def flush(self):
        phrase = b"".join(self.frames) if self.loud >= MIN_SPEECH else None
        self.frames = []
        self.loud = self.quiet = 0
        self.speaking = False
        return phrase


def recorder_running(pid):
    try:
        with open(f"/proc/{pid}/stat") as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"
    except (OSError, IndexError):
        return False


def skip_header(f):
    """Move to the first sample. False if the header is not written yet."""
    f.seek(0)
    head = f.read(4096)
    at = head.find(b"data")
    if at < 0 or len(head) < at + 8:
        return False
    f.seek(at + 8)
    return True


class Typist(threading.Thread):
    """Transcribes and types phrases in order. If it falls behind, it joins waiting phrases."""

    def __init__(self, script, still_wanted):
        super().__init__()
        self.script = script
        self.still_wanted = still_wanted
        self.queue = []
        self.ready = threading.Condition()
        self.closed = False
        self.texts = []
        self.error = ""

    def add(self, phrase):
        with self.ready:
            self.queue.append(phrase)
            self.ready.notify()

    def close(self):
        with self.ready:
            self.closed = True
            self.ready.notify()

    def take(self):
        with self.ready:
            while not self.queue and not self.closed:
                self.ready.wait()
            if not self.queue:
                return None
            audio = self.queue.pop(0)
            while self.queue and len(audio) + len(self.queue[0]) <= MAX_FRAMES * FRAME_BYTES:
                audio += self.queue.pop(0)
            return audio

    def call(self, args, **env):
        done = subprocess.run(["bash", self.script, *args], stdin=subprocess.DEVNULL,
                              capture_output=True, text=True, env={**os.environ, **env})
        if done.returncode != 0:
            raise RuntimeError(done.stderr.strip() or "transcription failed")
        return done.stdout.strip()

    def run(self):
        typer = os.environ.get("DICTATE_TYPER") or "wtype"
        try:
            while (audio := self.take()) is not None:
                if not self.still_wanted():
                    return
                with tempfile.NamedTemporaryFile(suffix=".wav") as tmp:
                    with wave.open(tmp, "wb") as out:
                        out.setnchannels(1)
                        out.setsampwidth(2)
                        out.setframerate(RATE)
                        out.writeframes(audio)
                    tmp.flush()
                    text = self.call(["transcribe", tmp.name])
                if not text or not self.still_wanted():
                    continue
                if typer != "none":
                    self.call(["type", (" " if self.texts else "") + text], DICTATE_COPY="0")
                self.texts.append(text)
            # The clipboard gets the whole text once, not one phrase at a time.
            if self.texts and self.still_wanted() and (typer == "none" or os.environ.get("DICTATE_COPY") == "1"):
                self.call(["type", " ".join(self.texts)], DICTATE_TYPER="none")
        except (RuntimeError, OSError) as e:
            self.error = str(e)


def main():
    script, wav_path, pid_path = sys.argv[1:4]
    try:
        with open(pid_path) as f:
            pid = int(f.read())
    except (OSError, ValueError):
        pid = 0                         # already stopped: just read what was recorded
    try:
        recording = open(wav_path, "rb")
    except OSError:
        return 0                        # already cancelled

    def still_wanted():
        # Cancelling deletes the recording, and a new one is a different file.
        try:
            return os.stat(wav_path).st_ino == os.fstat(recording.fileno()).st_ino
        except OSError:
            return False

    typist = Typist(script, still_wanted)
    typist.start()
    splitter = Splitter()
    started = False
    pending = b""
    while still_wanted() and typist.is_alive():
        running = recorder_running(pid)  # checked before reading, so the end is never missed
        started = started or skip_header(recording)
        data = recording.read() if started else b""
        pending += data
        while len(pending) >= FRAME_BYTES:
            frame, pending = pending[:FRAME_BYTES], pending[FRAME_BYTES:]
            phrase = splitter.feed(frame)
            if phrase:
                typist.add(phrase)
        if not running:
            break
        time.sleep(0.05)
    last = splitter.flush()
    if last:
        typist.add(last)
    typist.close()
    typist.join()

    if still_wanted():
        # On an error the recorder may still be running; dictate.sh stops it.
        if not recorder_running(pid):
            os.unlink(wav_path)
    print(" ".join(typist.texts))
    if typist.error:
        print(typist.error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
