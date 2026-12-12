# Liquid Glass Redesign + 20 s Preview Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the stacked form UI with a video-first Liquid Glass interface and replace the single-frame preview with a 20-second processed preview, played in a loop with a draggable comparison curtain.

**Architecture:**
- `VideoPipeline` gains an optional source time range: reader time ranges for video and audio, PTS rebased to zero, progress and duration measured against the range.
- `AppModel` gains a preview-clip state machine that renders the range to a temp file, measures speed and drives a synced two-player `ComparePlayerView`.
- The SwiftUI views are rebuilt around a full-window video stage with floating `glassEffect` panels.

**Tech Stack:** Swift 6.4, SwiftUI on macOS 26+ (Liquid Glass: `glassEffect`, `GlassEffectContainer`, `.buttonStyle(.glass/.glassProminent)` — check the SDK for exact spellings), AVFoundation/AVKit, Swift Testing.

**Spec:** docs/superpowers/specs/2026-12-12-ui-liquid-glass-design.md

## Global Constraints
- **UI text and accessibility:** all UI text in Spanish. Every interactive control has an accessibility label. With *Reducir transparencia* or *Aumentar contraste* on, glass panels become opaque (the system does this for `glassEffect`; verify, and don't layer custom translucency that ignores it).
- **Preview window:** 20 s. If the video is shorter than 20 s, the window covers the whole video. The default start is the current `initialPreviewTime` rule (≈10 % in). The window is clamped so it ends at or before the video's duration.
- **Preview output:** same settings as the full export (model, scale, frames, dedupe, codec, quality). It is written to an app temp directory and deleted on new input, on any settings change, on quit, and when a new preview replaces it.
- **Estimated export time:** only from a measured preview. `remaining ≈ (source frames of the full video) / (source frames per second measured in the preview)`. Without a preview, show no estimate.
- **Kept behaviours:**
  - quit and close confirmation during an export;
  - `ProcessInfo` activity while exporting;
  - completion notification;
  - refusal to export onto the input file;
  - export warnings shown after success;
  - `--check-models` and `--selftest-export`.
- **Removals:**
  - The single-frame preview (`PreviewRenderer`, "Generar vista", before/after still comparison) is removed.
  - `--selftest-preview` becomes `--selftest-preview <input> <out.mp4> [--start S] [--seconds 20]`, which renders a preview clip with the app defaults.
- **Window:** minimum 1000×680.
- **Tests:** `make test` pristine (no warnings); `make app` succeeds.
- **Commits:** trailer `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus
- A range near the end of the file (start + 20 s > duration) must be clamped, not fail. A very short video (< 20 s) previews entirely.
- In a range export with `--frames double` and dedupe, the first output frame is at PTS 0. Interpolation must not reach back before the range start. A long hold that started before the range must not be dropped.
- Audio in a range export starts in sync at 0 and ends at the range end (passthrough and AAC paths).
- Changing a setting or the window position while a preview renders cancels it cleanly: no stale clip is shown and no temp files are left behind.
- The two players stay in sync across loops (drift under one frame), and the curtain still works when the processed clip has a different frame rate or size from the original.

---

### Task 1: Time-range export in the engine

**Files:**
- Modify: `Sources/UpscaleCore/Export/VideoPipeline.swift`, `Sources/UpscaleCore/Export/ExportSettings.swift` (only if the plan needs the range duration)
- Test: `Tests/UpscaleCoreTests/` (pipeline tests; reuse `Support/SyntheticVideo.swift`)

**Interfaces:**
- Produces: `VideoPipeline.init(input:settings:destination:range:upscaler:interpolator:)` with `range: CMTimeRange? = nil`. When `range` is non-nil it is clamped to `[0, input.duration]`. An empty range after clamping throws `PipelineError.emptyRange`, with a Spanish description. The output starts at 0, and `ExportProgress.fraction` is measured against the range duration.

- [ ] **Step 1: Failing tests**
  - (a) A 60 s synthetic clip with audio, `range = 20 s…40 s`, `.original`: the output duration is 20 s ± 1 frame, the first video PTS is 0, the audio duration is 20 s ± 50 ms, and the first frame's content equals source frame at 20 s. Use the synthetic clip's per-frame marker if it has one; otherwise add one.
  - (b) The same range with `.double` and dedupe on an on-twos clip: the frame count is 2·20·fps ± 2, PTS spacing is exact and starts at 0.
  - (c) `range = 50 s…70 s` on the 60 s clip: clamped to 10 s.
  - (d) `range` entirely past the end: `emptyRange`.
  - (e) Progress reaches 1.0 for a range export.
- [ ] **Step 2:** Implement:
  - set `reader.timeRange` on the video reader and on each audio job's reader;
  - rebase PTS by `-range.start` before scheduling (analyzer and scheduler see rebased times);
  - use the range duration for the sink and progress, and for the end-of-stream hold handling.
- [ ] **Step 3:** Run the tests until they pass, then run the full `make test` (pristine).
- [ ] **Step 4:** Commit.

### Task 2: Preview-clip state and the comparison player

**Files:**
- Modify: `Sources/IAUpscaling/AppModel.swift`, `Sources/IAUpscaling/SelfTest.swift`, `Sources/IAUpscaling/IAUpscalingApp.swift`
- Create: `Sources/IAUpscaling/PreviewClip.swift` (state + temp-file management), `Sources/IAUpscaling/Views/ComparePlayerView.swift`
- Delete: `Sources/IAUpscaling/PreviewRenderer.swift` (and its uses)

**Interfaces:**
- Consumes: Task 1's `range:` parameter.
- Produces:
  - **On `AppModel`:**
    - `previewStart: Double` (the window start, clamped).
    - `previewDuration: Double`: `min(20, input.duration)`.
    - `previewState`: one of `.idle`, `.rendering(fraction: Double)`, `.ready(clipURL: URL, range: CMTimeRange)` and `.failed(String)`.
    - `func renderPreview()` and `func cancelPreview()`.
    - `estimatedExportDuration: Duration?`, from the measured preview speed.
    - `stageFrame: CGImage?`: the original frame at `previewStart`, debounced, for the stage before a preview exists.
  - **`ComparePlayerView(source: URL, sourceRange: CMTimeRange, processed: URL)`:**
    - two `AVPlayerLayer`s aspect-fit into the same rect;
    - a draggable vertical divider masking the processed layer, with the original on the left and the IA on the right;
    - a loop over the range, play/pause, and the original muted;
    - sync through `setRate(_:time:atHostTime:)` with a shared host time, re-synced at each loop boundary.

- [ ] **Step 1:** Write `PreviewClip` and `AppModel` preview logic:
  - Run one render at a time. A new render, a settings change, a window move or a new input cancels the old one and deletes its file.
  - Measure source fps as source frames in range / wall time.
  - Keep temp files in `FileManager.temporaryDirectory/IAUpscalingPreview/`, and clear them on launch and on quit.
- [ ] **Step 2:** Write `ComparePlayerView`, an `NSViewRepresentable` hosting the layers plus a SwiftUI overlay for the divider and controls. The divider uses the keyboard arrow keys when focused, and its accessibility label is "Cortina de comparación".
- [ ] **Step 3:** Rework `--selftest-preview` to render a clip with the app defaults and print its duration and frame count. Remove `PreviewRenderer`.
- [ ] **Step 4:** Verify:
  - `make test` and `make app`.
  - `--selftest-preview` on a synthetic 60 s clip with `--start 50` gives a 10 s clip.
  - The app's `AppModel` preview flow works on a synthetic clip, through a temporary hidden `--ui-demo` flag (see Task 3) or a manual run.
- [ ] **Step 5:** Commit.

### Task 3: Liquid Glass layout

**Files:**
- Modify or replace: `Sources/IAUpscaling/Views/ContentView.swift`, `SettingsPanel.swift`, `ExportBar.swift`, `DropZoneView.swift`, `SegmentedControl.swift` (if still used); delete `BeforeAfterView.swift`.
- Create (suggested): `Views/StageView.swift`, `Views/InfoBar.swift`, `Views/InspectorPanel.swift`, `Views/TimelineBar.swift`, `Views/ExportPill.swift`, `Views/EmptyStateView.swift`.

**Interfaces:**
- Consumes: Task 2's `AppModel` preview API and `ComparePlayerView`; the existing `plan`, `canExport`, export and cancel API.

The layout follows the spec, section "Interfaz Liquid Glass".

- [ ] **Step 1: Empty state.** A large glass drop card. The whole window accepts drops.
- [ ] **Step 2: Stage.** Shows `stageFrame`, or `ComparePlayerView` when the preview is `.ready`. Dark background, aspect-fit.
- [ ] **Step 3: Top info bar.** The file name and chips for resolution, fps, duration and audio track count. Add an interlaced, HDR or MKV warning chip when it applies. A "Cambiar" button.
- [ ] **Step 4: Right inspector.**
  - **Estilo** cards (Anime / Anime suave / Vídeo real, each with a one-line Spanish description), plus the denoise level for Vídeo real.
  - **Tamaño** (2× / 4× / Original), showing the final resolution from `plan`.
  - **Fluidez** (Original / ×2 / 60 / 120), showing the final fps.
  - **Avanzado**, collapsed: codec, quality, dedupe toggle.
  - Plan errors are shown inline.
  - Settings are disabled while exporting.
- [ ] **Step 5: Bottom timeline.**
  - A scrubber with a draggable 20 s window.
  - The "Vista previa (20 s)" button. While rendering it shows progress and becomes "Cancelar".
- [ ] **Step 6: Export.**
  - "Exportar" uses the prominent glass style and shows the estimate when known.
  - While exporting, a glass pill shows progress, time remaining and "Cancelar".
  - On success: "Mostrar en Finder" plus the warnings. On error: the message.
- [ ] **Step 7: Visual verification.**
  - Add a hidden `--ui-demo <video> [state]` launch flag that opens the video, and optionally renders a preview, so the window can be captured.
  - Capture the window with `screencapture -x -l <windowID>` in each state: empty, loaded, rendering, preview ready (curtain at 50 %), exporting, done.
  - Save the PNGs to `build/ui-shots/`.
  - Also capture *Reducir transparencia* on, if it can be toggled for the process (`defaults write -g` is not acceptable without asking). Otherwise, say so.
  - Use only synthetic clips (`upscale-bench --make-clip`). Never use files from `~/Movies`.
- [ ] **Step 8:** `make test` pristine, `make app`, `--check-models` exits 0. Commit.
