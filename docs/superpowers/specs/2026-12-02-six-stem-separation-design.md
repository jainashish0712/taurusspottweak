# Six-stem separation for the player (design)

Date: 2026-12-02 · Branch: `separate-dsp-and-stem` · Status: draft for the owner's approval

## Intent

The Stems page (`SGStemsViewController`) promises per-instrument control, but what runs today is not separation.
`SGStemsBridge.mm` → `spleeter_engine_process()` → `separator_process()` (`Shared/Stems/source_separator.cpp`) is a
mid/side trick that turns down whatever sits dead centre. At "vocals 0 %" off-centre vocals and the recording's own
reverb survive, and Audio effects' reverb (which correctly runs *after* stems, stage 1 before stage 3 in
`SGAudioPipeline`) smears that leftover into an audible ghost vocal. The owner wants real, Demucs-grade stems.

## Goals

- Six stems with a level each: **drums, bass, vocals, guitar, piano, other** (the owner said "strings/guitar":
  the model's stem is *guitar*; orchestral strings fall in *other*).
- Precise: vocals at 0 % removes the model's vocals, not "the centre".
- Stems are audible **no more than 10 s** after play, seek or track change (owner's limit).
- Everything after stems (Audio effects incl. reverb, Nagare, haptics, visualiser) hears the stem mix.

## Non-goals

- Exporting/saving stems to files. Splitting strings from other. A cloud/server separator. Android.
- Better quality than `htdemucs_6s` (BS-RoFormer SW is the later upgrade path; see Approaches).

## Anti-goals (a failure even if it "works")

- Spotify killed for memory (jetsam) or audible dropouts when stems are off or still loading.
- Deleting existing code: the owner's rule is **comment out / park, never delete**.
- Any `git commit`/push from this machine (owner's rule; work is handed over via the changes zip).

## Constraints (facts found)

- **Model:** Meta's `htdemucs_6s` (MIT). Input `mix [1, 2, 343980]` fp32 = stereo 44.1 kHz **7.8 s**; output
  `[1, 6, 2, 343980]` in order *drums, bass, other, vocals, guitar, piano*. Upstream calls it experimental: guitar is
  okay, piano has "a lot of bleeding and artifacts".
- **No public 6-stem Core ML build.** `schism-audio/htdemucs-6s-coreml` answers HTTP 401. Public, MIT:
  `StemSplitio/htdemucs-6s-onnx` (258 MB fp32, 136 MB fp16-weights; ~1.6 s per 7.8 s segment on an M4 Pro CPU,
  ~1.1 GB RAM in onnxruntime). A proven PyTorch → Core ML recipe exists for 4-stem `htdemucs`
  (`slaughters85j/pocket-tts-macos`, coremltools 9, six tracing patches). It reports that fp16 *with the iSTFT inside
  the graph* "catastrophically" breaks reconstruction, the Neural Engine rejects its graph, and fp32 is ~405 MB.
  None of this is measured on an iPhone.
- **Spotify's audio is pulled, not pushed.** Read-ahead of the decoder is bounded (`SGAudioSourceQueue`, verified
  queue bounds or "until mixer silence"); how many seconds it can give is unknown. Sing solves the same problem
  with a **delayed-original timeline**: `SGSingStream`/`SGSingTimeline` capture source PCM, play the original
  *delayed* while the model prepares (`Preparing`), switch to processed audio when far enough ahead (`Active`),
  and bypass if the worker falls behind (`Recovering`/`Draining`, `SGSingStopLateVocals`).
- **One source-processor slot** (`SGAudioPipelineSetSourceProcessor`), currently used by Sing.
- Prefs keys in use: `spotifyglass.nagare.stems.{enabled,vocals,drums,bass,other,mode}`.
- Model download pattern exists twice (`SGSingModel.m`, `SGSpleeterModelManager.m`).

## Approaches (owner picked A)

| | A. htdemucs_6s, Core ML, on device | B. BS-RoFormer SW, 6 stems | C. SCNet, 4 stems, Core ML |
|---|---|---|---|
| Stems | 6 | 6 | 4 |
| Quality | good; weak piano | best published (MVSEP: vocals 11.3, piano 7.83 dB) | medium |
| Ready iPhone model | no, we convert (recipe exists) | no, harder conversion; weights possibly non-commercial | yes (`simopa71/preso-stems`, ~23 MB) |
| Risk | medium (speed, memory) | high | low |

**Picked A** for six stems with an MIT model and a known conversion route. B replaces the model later behind the same
engine if it converts and runs fast enough. C is the 4-stem fallback if A cannot meet speed or memory on the phone.

## The design (decided)

1. **Model build (offline, on a Mac):** convert `htdemucs_6s` with the pocket-tts recipe adapted to 6 sources. Keep
   **STFT/iSTFT out of the graph** (Swift/Accelerate, like Sing's `SGStemSpectralDSP`) so the network itself can
   try fp16 and the Neural Engine; fall back to fp32 GPU if fp16 fails the gate. **Gate:** per-stem SI-SDR ≥ 25 dB
   against PyTorch on a 7.8 s chunk plus one real song. Output: one `.mlmodelc`, zipped, hosted by the owner
   (URL in prefs, as Sing does).
2. **Engine (`Shared/Stems`):** a source-side processor built on the Sing timeline pattern: capture source, play the
   original delayed by **L** seconds, run the model on a worker, switch to the stem mix when ready, bypass to delayed
   original if the worker falls behind. Windows: fixed 7.8 s model input, sliding by hop **H**, with **F** seconds of
   future context after the part that is played; overlap-added. Constraint for real time: inference per window < H.
   Start-up L = F + H + first inference ≤ **10 s**. Starting values: H = 3 s, F = 1.5 s (tuned on device).
3. **Mix:** output = Σ stem × level (0…2, 1 = original). All levels at 1 skips the model and plays the original
   (no latency added when stems are off).
4. **Sing and stems share the one source slot: mutually exclusive.** Turning one on turns the other off, with a note
   on both pages.
5. **UI:** add Guitar and Piano rows to `SGStemsViewController` (same slider/meter rows); a model download row with its
   size; a status line (Downloading / Preparing / Running / Too slow on this iPhone).
6. **Parked, not deleted:** the mid/side call in `spleeter_engine_process()` is commented out with a future-scope note;
   `source_separator.cpp`, the Spleeter and SCNet scaffolding stay in the tree untouched.
7. **Safety:** load the model off the main thread; on load failure, memory warning or repeated late windows, bypass
   and say why on the page.

## Left to the builder

- Exact H/F/L values, ring sizes and window cross-fade shape, within the 10 s and real-time constraints.
- Swift vs ObjC++ split, file names, how the timeline code is shared with Sing (reuse vs copy).
- Prefs keys for guitar/piano (follow the existing `spotifyglass.nagare.stems.*` naming).
- Mode presets (Karaoke etc.) mapped onto 6 levels.

## Verification

- Conversion gate above (Mac). An offline harness run on a known song: stems sum back to the mix within ‑40 dB.
- On device: time to stems after play/seek (≤ 10 s), worker time per window vs H, memory headroom with Spotify,
  vocals 0 % + reverb 50 % by ear, no change in sound or latency with stems off.
