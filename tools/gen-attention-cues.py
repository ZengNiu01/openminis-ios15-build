#!/usr/bin/env python3
"""Generate distinct, short in-app notification cues (16-bit mono 44.1 kHz WAV).

Each cue is a small additive-synthesis motif so the user can tell event types
apart by ear without looking at the screen. No external assets are used.
"""
import math
import os
import struct
import wave

RATE = 44100
OUT = os.path.join(os.path.dirname(__file__), "..", "src", "ios", "Resources", "TaskCues")

# (frequencies Hz, note seconds, gap seconds, gain, waveform)
CUES = {
    # Build finished / started: rising major triad, confident.
    "minis-build": ([523.25, 659.25, 783.99], 0.085, 0.025, 0.42, "sine"),
    # Install: two-note lift, lighter than build.
    "minis-install": ([659.25, 987.77], 0.10, 0.03, 0.38, "sine"),
    # Network problem: falling minor third, low and dull.
    "minis-network": ([392.00, 311.13], 0.14, 0.03, 0.40, "triangle"),
    # Session paused: single soft low pulse.
    "minis-paused": ([293.66], 0.22, 0.0, 0.36, "sine"),
    # Session resumed / really reconnected: bright rising fifth.
    "minis-resumed": ([587.33, 880.00], 0.10, 0.04, 0.42, "sine"),
    # Respring / logout warning: two hard low beeps.
    "minis-respring": ([261.63, 261.63], 0.12, 0.10, 0.50, "square-soft"),
    # Context compaction: gentle three-note arpeggio.
    "minis-compact": ([587.33, 698.46, 880.00], 0.07, 0.02, 0.30, "sine"),
    # Failure: descending tritone, clearly negative.
    "minis-error": ([466.16, 329.63], 0.16, 0.04, 0.42, "triangle"),
    # Generic success: two-note major third.
    "minis-success": ([523.25, 659.25], 0.09, 0.03, 0.36, "sine"),
}


def tone_sample(freq, t, kind):
    phase = 2.0 * math.pi * freq * t
    if kind == "sine":
        return math.sin(phase)
    if kind == "triangle":
        return 2.0 / math.pi * math.asin(math.sin(phase))
    # soft square: odd harmonics with fast roll-off, no harsh edges
    s = math.sin(phase)
    s += math.sin(3 * phase) / 9.0
    s += math.sin(5 * phase) / 25.0
    return max(-1.0, min(1.0, s * 1.15))


def envelope(t, duration):
    attack = min(0.012, duration * 0.25)
    release = min(0.05, duration * 0.45)
    if t < attack:
        return t / attack
    if t > duration - release:
        return max(0.0, (duration - t) / release)
    return 1.0


def render(freqs, note, gap, gain, kind):
    frames = []
    for i, freq in enumerate(freqs):
        n = int(RATE * note)
        for k in range(n):
            t = k / RATE
            frames.append(tone_sample(freq, t, kind) * envelope(t, note) * gain)
        if i != len(freqs) - 1:
            frames.extend([0.0] * int(RATE * gap))
    # 8 ms fade-out to avoid a click at the end
    fade = int(RATE * 0.008)
    for k in range(min(fade, len(frames))):
        frames[-1 - k] *= k / fade
    return frames


def main():
    os.makedirs(OUT, exist_ok=True)
    for name, (freqs, note, gap, gain, kind) in CUES.items():
        frames = render(freqs, note, gap, gain, kind)
        path = os.path.join(OUT, name + ".wav")
        with wave.open(path, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(RATE)
            w.writeframes(b"".join(struct.pack("<h", int(max(-1, min(1, s)) * 32767)) for s in frames))
        print(f"{path}: {len(frames) / RATE:.2f}s")


if __name__ == "__main__":
    main()
