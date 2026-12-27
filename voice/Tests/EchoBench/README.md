# File-only playback benchmark

The test harness is not a SwiftPM product dependency. The split filter now
lives in `Sources/CEcho` and is also used by the live app. `build.sh` downloads **source**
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
  The original test shipped no upstream code. The new CEcho target vendors
  only the AEC3/Abseil subset below; no Speex or prebuilt binaries.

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

## Split detection and transcription

Build the adapters as above, including `Split.h`. Keep the original raw/AEC3
baseline log. From `voice/`, after setting `WRANGLE_ECHO_BENCH=1`:

```sh
export ECHO_SPLIT="$scratch/aec3.dylib"
ECHO_SET=tune nice swift test -c release -j 3 --filter EchoBench > "$scratch/calibration"
ruby Tests/EchoBench/split.rb "$scratch/calibration"
ECHO_SET=test nice swift test -c release -j 3 --filter EchoBench > "$scratch/split"
ruby Tests/EchoBench/split.rb "$scratch/test" "$scratch/split"
ECHO_SET=second nice swift test -c release -j 3 --filter EchoBench > "$scratch/second"
ruby Tests/EchoBench/split.rb "$scratch/second"
```

* Calibration: 38 original + 16 quiet and 12 each music-only and user over
  music, reusing calibration texts and voices. Requiring two consistent
  delay matches before calling a jump avoided false holds over tonal music.
  Final calibration: 10 edits/110 quiet words, no losses, zero other edits,
  zero false except 2/min in stream. One frozen candidate evaluated once on
  each test set. The earlier default AEC3 music false transcripts were “And”,
  “That's”, “I think that's”, “Ooh.” No transcript enters the filter.
* Strong Silero on normal AEC3. For transcription, use the exported linear
  residual with a soft spectral mask: 20 ms sine windows, 10 ms hop, complex
  coherence across four bins and recent frames, aligned render power scaled
  by estimated room gain. Also run a second Silero on this audio; use the
  larger probability when at least two 10 ms frames in a chunk have excess
  power above 18% of predicted echo plus a noise floor. Same segmenter and
  lead-in. Keep a sentence with at least 16 such frames in voiced chunks.
  Simulate that decision from logged counts, including rejected ASR results.
* The gap test assumes a transport that flags missing samples, not knowledge
  of the acoustic path. Jumps are inferred from first differences. Discount
  evidence for 1.2 s, strongest in the first 400 ms, not an added wait.
  No-render prefix bypasses both outputs exactly. After sustained render
  silence, discard the hold. This cannot guarantee preservation of short
  interjections coincident with missing data or reacquisition.
* Measured impulse lags: 128 samples strong, 224 masked linear (64 linear
  plus 160 overlap-add). With framing, max 24 ms algorithmic delay above
  existing chunks; no additional segment lookahead. CPU adds the second
  VAD and evidence vote pass over scored audio. Excludes ASR and normal
  VAD, as above. Does not measure wall-clock scheduling or live I/O.
* Second set generated after the first evaluation: 20 new command/story
  pairs, Tara/Aman vs Eddy/Flo, new reflection taps, tail and noise seeds,
  new instrumental variants. Ten conditions per pair. `oldTalk` and
  `oldSong` denote the original level convention, now with balanced voices.
  All three paths evaluated together. No threshold changes between sets.

### Results and gate

Raw / default AEC3 / split. False sentences per 20 trials (stream per
minute); speech entries are word edits (lost sentences), 111 reference
words per condition on set 1 and 105 on set 2. Lost still means no common
word. The second set is the deciding result.

| Case | Set 1 (282) | Set 2 (200) |
|---|---|---|
| Warm | 20 / 0 / 0 | 20 / 1 / 0 |
| Cold | 20 / 2 / 0 | 20 / 10 / 1 |
| Music | 1 / 4 / 0 | 4 / 2 / 0 |
| Original video | 20 / 1 / 0 | — |
| Speech over music, no user | 20 / 0 / 0 | — |
| Jump | 20 / 9 / 2 | — |
| Gap | 20 / 17 / 0 | — |
| Stream | 2 / 3 / 2 | — |
| Alone | 0 (0) / 0 (0) / 0 (0) | 2 (0) / 2 (0) / 2 (0) |
| Original video + user | 24 (1) / 22 (1) / 0 (0) | 25 (0) / 20 (0) / 3 (0) |
| Music + user | 0 (0) / 7 (0) / 0 (0) | 4 (0) / 7 (0) / 1 (0) |
| Stop | 184 (0) / 1 (0) / 1 (0) | 160 (0) / 6 (0) / 2 (0) |
| Quiet | 175 (7) / 106 (14) / 5 (0) | 160 (10) / 90 (12) / 16 (0) |
| Equal | 107 (4) / 15 (0) / 1 (0) | 105 (7) / 25 (1) / 3 (0) |
| Loud | 1 (0) / 2 (0) / 1 (0) | 3 (0) / 8 (0) / 3 (0) |

Pass on both sets: warm ≤2, cold ≤4, music ≤raw+1; no additional
losses or edits in any equal-or-louder or post-playback condition; no
additional quiet losses; exact no-playback samples. Pass for algorithmic
delay (24 ms ≤50 ms) and CPU (2.42% first set, 2.24% repeat calibration,
<5% of one core). Discarded timing from the interrupted second run.
Synthetic rooms, voices and instrumental tracks do not establish live
device latency, echo control across route changes, or real conversation
accuracy. Stream leakage and jump false starts remain.

### Short words (shipping filter, file-only)

From `voice/`, with the model caches above (no adapters required):

```sh
WRANGLE_ECHO_BENCH=1 ECHO_SET=short nice -n 19 swift test -c release -j 2 --filter EchoBench > .build/short.log
nice -n 19 ruby Tests/EchoBench/short.rb .build/short.log
```

Samantha, Rishi, Tara and Aman each say stop, wait, no, yes, cancel and hold on
once per cell. Start = simultaneous file starts, warm = 10 s of the same kind
of sound followed by 400 ms before the command. Levels follow the RMS convention
above. Compare **nonempty / exact** out of 24, raw → filtered. Exact requires a
kept sentence matching the entire command after case and punctuation removal.
A nonempty transcript can be entirely the video, not the command. The gate is on
exact counts, not the number of nonempty transcripts. This scores recognition
of yes, not acceptance of a confirmation (still requires quiet).

| Source | −10 dB | 0 dB | +10 dB |
|---|---|---|---|
| Video start | 24/0 → 4/2 | 24/0 → 17/12 | 24/1 → 22/19 |
| Video warm | 24/0 → 5/4 | 24/0 → 23/22 | 24/1 → 24/24 |
| Music start | 22/19 → 22/19 | 24/23 → 24/23 | 24/24 → 24/24 |
| Music warm | 16/14 → 16/14 | 23/21 → 23/21 | 24/21 → 24/21 |

Lowering the vote floor alone cannot recover words already distorted by the
mask. For strongly periodic reference chunks, use the microphone for both
VAD and ASR with normal raw votes; keep adapting the canceller. Rechecked
both video-only sets with this rule: warm 0/20 and 0/20, cold 0/20 and 1/20.
These are regression sets, not fresh validation: we inspected them during
development. Synthesized tonal music is not representative of all music;
periodic speech or music under speech could leak. Quiet words over video
remain difficult. CPU numbers above predate this extra check.

### Shipping sources

`Sources/CEcho/vendor` contains unmodified files from the two pinned
archives in `build.sh`: the union of relative WebRTC and Abseil paths in
`aec3/*.d` from `-MMD`, plus the licenses and notices enumerated in
`THIRD_PARTY_NOTICES.md`. The CLT release target alone took 55.25 s on
Apple silicon (`DEVELOPER_DIR=/Library/Developer/CommandLineTools nice -n 19
swift build -c release -j 2 --target CEcho`), not an end-to-end install time.
`PlaybackFilter` owns the native state and aligns both streams by buffering
the faster one. The live ear uses the same chunk and vote API;
these file benchmarks do not test the tap or the devices.
