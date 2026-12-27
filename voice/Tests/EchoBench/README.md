# File-only playback benchmark

Nothing here is a SwiftPM product dependency. `build.sh` downloads **source**
archives, checks SHA-256 before extraction and builds only the linked subset
with the Apple silicon CLT. No brew, configure, CMake or Meson needed. Run from
`voice/` with the app's Parakeet Ultra and Silero caches already populated:

```sh
bench=$PWD/Tests/EchoBench
scratch=$(mktemp -d)
(cd "$scratch" && nice bash "$bench/build.sh")
export WRANGLE_ECHO_BENCH=1 ECHO_LIBS="$scratch"
ECHO_SET=tune nice swift test -c release -j 3 --filter EchoBench > "$scratch/tune"
ECHO_SET=test nice swift test -c release -j 3 --filter EchoBench > "$scratch/test"
ruby "$bench/report.rb" "$scratch/tune" "$scratch/test"
```

Only point `ECHO_LIBS` at your own build: the test loads native code. Leave
it unset for just raw and the original prototype. Speech is `say -o` to
temporary WAV files; there is no live capture, playback or audio session.

* `oldVideo`, `oldMusic`, `alone`, `oldTalk`, `oldSong` repeat the original
  20 cases each. Test voices are Samantha/Rishi vs Daniel/Karen, balanced
  across pairings. Calibration uses four other texts per side, Moira/Tessa
  and independent diffuse room tails. Rooms include nonlinear gain, fractional
  delay (20–300 ms) and ±50–100 ppm drift. Synthetic, not measured responses.
* `warm` and all new conditions except `cold` and `stream` process 10 s of
  speech before the scored window. VAD/ASR start fresh at that boundary so
  pre-roll words do not count. `bed` is spoken voice over procedural music.
  `jump` switches delay by 50 ms; `gap` removes 200 ms of reference only.
  `stream` combines both disturbances over two 30 s tracks with short pauses:
  the summed count is per minute. A false sentence is a nonempty ASR result
  from the app's segmenter, not each punctuation mark in a long transcript.
* `quiet`, `equal`, `loud` use −10/0/+10 dB relative to echoed program RMS
  over the scored playback interval. `stop` starts a command at playback end.
  Word errors are Levenshtein edits against the command, including insertions.
  Lost means no expected token survived (even a common word can mask a loss);
  also report removals, new losses and any increase in edits due to the check.
* Check only at `.ended`: compare aligned energies, require reference and
  pre-cancellation speech, and veto a surviving independent voiced chunk.
  Score every segment before ASR. Simulate discards from the same transcripts
  to avoid recognizer variation. `report.rb` sets a conservative threshold per
  filter from calibration only. It never uses text to choose a discard.
* CPU is process CPU time / audio duration, as % of one core. Include creation,
  copies, alignment and DSP, plus the extra raw VAD and feature pass for the
  check. Exclude synthesis, simulation, normal output VAD and ASR. The raw VAD
  cost is measured over scored audio; DSP includes pre-roll. No real-time
  scheduling or tap overhead. An impulse with zero render measured 128 samples
  (AEC3) or 160 (Speex) of internal lag; compensate only when scoring. Allow
  another 10 ms for framing. The prototype uses existing 64 ms mic batches,
  no further lookahead. The end check waits for no extra audio.

## Source footprint

Unique CLT `-MMD` dependencies excluding `Adapters.cc` and license files,
clean compile + link with three jobs (one local run, not SwiftPM timings):

* webrtc-audio-processing 2.1 AEC3, default alignment and suppressor, plus
  Abseil 20240722.1: 263 files / 2,034,440 bytes (52 Abseil files), 47 s.
  Retain WebRTC BSD-3-Clause copyright/disclaimer and PATENTS, Ooura FFT
  notice and applicable third-party notices, Abseil Apache-2.0 license and
  attribution, marking modified files.
* SpeexDSP 1.2.1 float, 250 ms MDF, 40 ms rolling delay estimate, preprocessor
  with residual suppression (−40/−15 dB defaults): 16 files / 185,675 bytes,
  1.7 s. Retain Xiph BSD-3-Clause COPYING and individual file notices,
  including the smallft/FFTPACK attribution.
* `Sources/wrangle-voice/Echo.swift`: 1 file / 2,955 bytes, 0.79 s for
  `swiftc -O -parse-as-library -c` with a warm SDK cache, no new license.
  No upstream source or binaries are distributed by this test.

## Held-out results on Apple silicon

38 calibration and 282 held-out trials per path. Check cutoffs (residual / mic
energy): prototype 0.02415, AEC3 0.00345, Speex 0.10. False counts are per 20
except the stream. Errors include the original trials. All 20 no-playback
waveforms matched for each path.

| Path | Old video | Cold | Warm | Bed | Jump | Gap | Stream/min | Errors/777 | Lost/140 | CPU % |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Raw | 20 | 20 | 20 | 20 | 20 | 20 | 2 | 491 | 12 | — |
| Prototype | 12 | 11 | 5 | 4 | 6 | 16 | 12 | 119 | 14 | 0.21 |
| + check | 9 | 5 | 5 | 3 | 6 | 16 | 6 | 119 | 14 | 0.34 |
| AEC3 | 1 | 2 | 0 | 0 | 9 | 17 | 3 | 153 | 15 | 1.76 |
| + check | 1 | 2 | 0 | 0 | 8 | 17 | 3 | 155 | 16 | 1.88 |
| Speex | 20 | 20 | 20 | 19 | 20 | 20 | 2 | 290 | 8 | 0.50 |
| + check | 20 | 20 | 15 | 10 | 19 | 20 | 2 | 287 | 10 | 0.62 |

**Do not enable any path.** AEC3 meets the steady warm false-sentence target
but lost 14/20 quiet commands even before the check. The check removed one
more quiet command with AEC3 and two with Speex by the overlap metric. No
threshold was retuned after seeing that failure. On the original user-over-
video trial, errors / 111 were raw 24, prototype 0, AEC3 22, Speex 0. Stream
counts alone are misleading: one long transcript can contain a whole video.
