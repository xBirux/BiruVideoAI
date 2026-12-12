# IAUpscaling Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A native macOS app that upscales video (2×/4×) with local Core ML Real-ESRGAN models and raises its frame rate with Apple's built-in ML frame interpolation, with anime-aware repeat/cut handling.

**Architecture:** A Swift package with a testable engine library (`UpscaleCore`) and a SwiftUI executable (`IAUpscaling`), assembled into a `.app` by a Makefile. The engine streams frames in memory: AVAssetReader → analyzer (repeats/cuts) → tiled Core ML upscaler (unique frames only) → timing scheduler + `VTFrameProcessor` interpolation → AVAssetWriter, with audio passthrough. A one-off Python script converts the PyTorch weights to `.mlpackage` files committed to the repo.

**Tech Stack:** Swift 6.4, SwiftUI, Swift Testing, Core ML, AVFoundation, VideoToolbox (`VTFrameRateConversion*`), Accelerate/vImage; Python 3.11 via `uv` + torch + coremltools (dev-time only).

**Spec:** `docs/superpowers/specs/2026-12-12-iaupscaling-design.md`

## Global Constraints

- Apple Silicon, deployment target **macOS 26.0**.
- No runtime dependencies outside the OS (no ffmpeg, no Python in the app). Python only in `tools/`.
- Everything streams in memory: never write intermediate frames to disk.
- Max output **7680×4320**; H.264 output max **4096×2304** (larger → H.264 option disabled with a message).
- Upscale first, then interpolate, and only *unique* frames go through the upscaler.
- Models: *Anime* = `realesr-animevideov3` (SRVGGNetCompact, num_feat 64, num_conv 16, ×4, PReLU). *Vídeo real* = `realesr-general-x4v3` blended with `realesr-general-wdn-x4v3` by weight interpolation, exported as 3 variants: Baja d=0.2, Media d=0.5, Alta d=1.0 (weights `d·general + (1−d)·wdn`). Source: `https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/<name>.pth`.
- Core ML input: fixed tile **256×256** (`TensorType` fp16, shape `[1,3,256,256]`, RGB 0…1), output `[1,3,1024,1024]`; tile overlap **16 px**; edge padding by pixel replication.
- 2× = run 4× then Lanczos downscale (vImage).
- `VTFrameRateConversion` needs IOSurface-backed **`kCVPixelFormatType_64RGBAHalf` ('RGhA')** buffers (verified on this Mac). This is the engine's internal frame format after upscaling.
- Repeat detection: luma thumbnail **128 px wide**, **8×8 blocks**; frame is a repeat if **every** block's mean abs diff < `repeatThreshold = 3.0` (0–255 scale). Cut if whole-thumbnail mean abs diff > `cutThreshold = 35.0`. Initial values, tuned in Task 12.
- Hold limit: interpolate between unique frames only if they are **≤ 3 source frames** apart; otherwise hold the first and interpolate only across the final source interval. Across a cut: hold the earlier frame until the cut, no interpolation.
- Target fps: ×2 = 2·source. 60/120: use 60000/1001 (resp. 120000/1001) when the source is an NTSC rate (23.976, 29.97, 59.94), else 60 (resp. 120). Options whose target ≤ source fps are disabled.
- Bitrate = w·h·fps·bpp; bpp HEVC Media/Alta/Máxima = 0.05/0.08/0.12; H.264 = 1.5× those.
- Audio: passthrough of all audio tracks; if the container rejects the format, AAC 256 kbps.
- Output written to `<name>.partial.<ext>` in the destination folder, renamed on success, deleted on cancel/failure.
- Rejected inputs with clear Spanish messages: no video track, unreadable container (MKV/AVI: "Este formato no lo puede leer macOS. Conviértelo a MP4 sin pérdida (remux) y vuelve a intentarlo."), plus warnings (not errors) for HDR ("Se procesará como SDR") and interlaced ("El vídeo es entrelazado; el resultado puede mostrar peine").
- UI copy in Spanish, as in the spec mockup.

## Review Focus

1. **Odd dimensions** (e.g. 853×480, 1440×1080, odd widths) — tiles at the right/bottom edges must not leave seams or black borders; output size exactly ×scale (even-rounded for the encoder). Test in Task 3/4.
2. **Variable frame rate phone video** — scheduler must use real PTS, not frame indices; output stays in sync with audio. Test in Task 6 (jittered PTS) and Task 9.
3. **Rotated phone video** (`preferredTransform`) — output keeps the same orientation. Test in Task 9.
4. **No audio track / several audio tracks** — export succeeds; every audio track is copied. Test in Task 9.
5. **Cancel mid-export** — no `.partial` file left behind and no file at the destination. Test in Task 9.

---

### Task 1: Project scaffold

**Files:**
- Create: `Package.swift`, `.gitignore`, `Makefile`, `Sources/UpscaleCore/UpscaleCore.swift`, `Sources/IAUpscaling/IAUpscalingApp.swift`, `Tests/UpscaleCoreTests/SmokeTests.swift`

**Interfaces:**
- Produces: library target `UpscaleCore`, executable target `IAUpscaling` (depends on `UpscaleCore`), test target `UpscaleCoreTests`; `platforms: [.macOS("26.0")]`, swift-tools-version 6.2+.

- [ ] **Step 1:** `git init`, `.gitignore` with `.build/`, `build/`, `tools/.venv/`, `tools/weights/`, `*.partial.*`, `.DS_Store`.
- [ ] **Step 2: Write the failing test** `SmokeTests.versionIsSet`: `#expect(UpscaleCore.version == "0.1.0")`.
- [ ] **Step 3:** Run `swift test` → FAIL (`version` undefined).
- [ ] **Step 4:** Add `public enum UpscaleCore { public static let version = "0.1.0" }` and a minimal SwiftUI `@main` app showing "IAUpscaling".
- [ ] **Step 5:** Run `swift test` → PASS; `swift build` succeeds.
- [ ] **Step 6:** Commit `chore: scaffold Swift package`.

### Task 2: Model conversion to Core ML

**Files:**
- Create: `tools/convert_models.py`, `tools/README.md`
- Create (generated, committed): `Models/AnimeV3.mlpackage`, `Models/GeneralV3Low.mlpackage`, `Models/GeneralV3Medium.mlpackage`, `Models/GeneralV3High.mlpackage`
- Modify: `Makefile` (target `models`)

**Interfaces:**
- Produces: four `.mlpackage` files, input name `input` and output name `output` (both fp16 tensors per Global Constraints).

- [ ] **Step 1:** `brew install uv`; `uv venv tools/.venv --python 3.11`; install `torch coremltools numpy`.
- [ ] **Step 2:** Write `convert_models.py`: downloads the three `.pth` into `tools/weights/`, defines `SRVGGNetCompact` (conv → act → `num_conv`×(conv, act) → conv to `3·16` channels → `PixelShuffle(4)` → add nearest-upsampled input), loads `params` (fall back to `params_ema`), blends the general variants, traces at `[1,3,256,256]`, converts with `ct.convert(..., inputs=[ct.TensorType(name="input", shape=(1,3,256,256), dtype=np.float16)], outputs=[ct.TensorType(name="output", dtype=np.float16)], minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16)`.
- [ ] **Step 3:** Built-in check: for each model, run a random tile through PyTorch and Core ML; assert PSNR > 40 dB, else exit 1.
- [ ] **Step 4:** Run `make models` → prints PSNR per model, all > 40 dB, four `.mlpackage` in `Models/`.
- [ ] **Step 5:** Commit `feat: Core ML conversion of Real-ESRGAN v3 models`.

### Task 3: Tile geometry

**Files:**
- Create: `Sources/UpscaleCore/Upscale/TileGrid.swift`
- Test: `Tests/UpscaleCoreTests/TileGridTests.swift`

**Interfaces:**
- Produces: `public struct Tile: Equatable { let readRect: CGRect /* source, 256×256, may exceed image → replicate */; let writeRect: CGRect /* dest region it owns, scaled */; let cropInTile: CGRect /* region of the 1024×1024 output to copy */ }`; `public struct TileGrid { init(width: Int, height: Int, tile: Int = 256, overlap: Int = 16, scale: Int = 4); let tiles: [Tile] }`.

- [ ] **Step 1: Write failing tests:** `writeRectsCoverOutputExactlyOnce` (for 300×170, 853×480, 1920×1080, 256×256, 100×50: union of `writeRect` areas == width·height·16 and no two intersect); `cropMatchesWriteSize` (every `cropInTile.size == writeRect.size`); `singleTileForSmallImage` (100×50 → 1 tile).
- [ ] **Step 2:** `swift test --filter TileGridTests` → FAIL.
- [ ] **Step 3:** Implement: step = tile − 2·overlap; each tile owns its core region; interior seams cut at the middle of the overlap (hard crop of the margin, no blending).
- [ ] **Step 4:** Tests PASS.
- [ ] **Step 5:** Commit `feat: tile grid geometry`.

### Task 4: Core ML upscaler

**Files:**
- Create: `Sources/UpscaleCore/Upscale/FrameUpscaler.swift`, `Sources/UpscaleCore/Upscale/CoreMLUpscaler.swift`, `Sources/UpscaleCore/Upscale/ModelCatalog.swift`, `Sources/UpscaleCore/Frames/PixelBuffers.swift`
- Test: `Tests/UpscaleCoreTests/CoreMLUpscalerTests.swift`

**Interfaces:**
- Consumes: `TileGrid` (Task 3), models (Task 2).
- Produces:
  - `public enum UpscaleModel: String, CaseIterable { case anime, generalLow, generalMedium, generalHigh }`
  - `public enum ModelCatalog { static func url(for: UpscaleModel) throws -> URL }` — looks in `Bundle.main.resourceURL/Models/<Name>.mlmodelc`, then `$IAU_MODELS_DIR`, then compiles `Models/<Name>.mlpackage` from the repo with `MLModel.compileModel(at:)` and caches it (tests).
  - `public protocol TileRunner: Sendable { func run(_ tile: MLMultiArray) throws -> MLMultiArray }` (lets tests inject a fake).
  - `public protocol FrameUpscaler: Sendable { var factor: Int { get }; func upscale(_ src: CVPixelBuffer) throws -> CVPixelBuffer }` — input BGRA 8-bit, output IOSurface-backed `64RGBAHalf` of size src·factor.
  - `public final class CoreMLUpscaler: FrameUpscaler { init(model: UpscaleModel, outputScale: Int /* 2 or 4 */, computeUnits: MLComputeUnits = .all) throws; init(runner: TileRunner, outputScale: Int) }`
  - `PixelBuffers.make(width:height:format:) -> CVPixelBuffer` (IOSurface-backed), `PixelBuffers.toBGRA8(_:) -> CVPixelBuffer`.

- [ ] **Step 1: Write failing tests:**
  - `stitchedEqualsWholeImageWithNearestRunner`: a fake `TileRunner` doing nearest-neighbour ×4; on a random-noise 300×170 BGRA image, output equals direct nearest ×4 of the full image (max abs diff < 1/255). Proves no seams/edge errors.
  - `outputSizeAndFormat`: real `.anime` model on 853×480 → 3412×1920, format `'RGhA'`; with `outputScale: 2` → 1706×960.
  - `realModelKeepsFlatColor`: a flat mid-grey 256×256 input stays grey (mean within 0.03) with every model.
- [ ] **Step 2:** `swift test --filter CoreMLUpscalerTests` → FAIL.
- [ ] **Step 3:** Implement: copy each `readRect` (edge-replicated) into a reused `[1,3,256,256]` fp16 `MLMultiArray`, run, copy `cropInTile` into the `writeRect` of the 4× RGhA buffer; for scale 2, `vImageScale_ARGB16F` (Lanczos) into the final buffer. Use `MLPredictionOptions` with reused output backing.
- [ ] **Step 4:** Tests PASS.
- [ ] **Step 5:** Commit `feat: tiled Core ML upscaler`.

### Task 5: Frame analyzer (repeats and cuts)

**Files:**
- Create: `Sources/UpscaleCore/Timing/FrameAnalyzer.swift`
- Test: `Tests/UpscaleCoreTests/FrameAnalyzerTests.swift`

**Interfaces:**
- Produces: `public enum FrameKind: Equatable { case unique, duplicate, cut }` (`cut` = unique and starts a new shot); `public struct FrameAnalyzer { init(repeatThreshold: Double = 3.0, cutThreshold: Double = 35.0); mutating func classify(_ bgra: CVPixelBuffer) -> FrameKind }` (first frame → `.unique`).

- [ ] **Step 1: Write failing tests:** `identicalFrameIsDuplicate`; `lightNoiseIsDuplicate` (±1 noise on 1280×720 → `.duplicate`); `smallLocalChangeIsUnique` (a 40×20 px patch changes by 80 levels on a 1280×720 frame — like a mouth flap → `.unique`); `differentShotIsCut` (two unrelated random images → `.cut`); `firstFrameIsUnique`.
- [ ] **Step 2:** FAIL.
- [ ] **Step 3:** Implement: vImage downscale to 128 px wide, Rec.709 luma, per-8×8-block mean abs diff vs the previous thumbnail.
- [ ] **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat: repeat and cut detection`.

### Task 6: Output timing scheduler

**Files:**
- Create: `Sources/UpscaleCore/Timing/FrameScheduler.swift`, `Sources/UpscaleCore/Timing/FrameRateTarget.swift`
- Test: `Tests/UpscaleCoreTests/FrameSchedulerTests.swift`

**Interfaces:**
- Produces:
  - `public enum FrameRateTarget: Equatable { case original, double, fps60, fps120; func outputRate(source: Double) -> CMTime? /* frame duration; nil if disabled */ }`
  - `public struct SourceFrame { let index: Int; let pts: CMTime; let kind: FrameKind }`
  - `public enum OutputFrame: Equatable { case copy(sourceIndex: Int, pts: CMTime); case interpolate(from: Int, to: Int, phase: Float, pts: CMTime) }` (indices refer to *unique* source frames)
  - `public struct FrameScheduler { init(target: FrameRateTarget, sourceFrameDuration: CMTime, dedupe: Bool, holdLimit: Int = 3); mutating func push(_ f: SourceFrame) -> [OutputFrame]; mutating func finish(endPTS: CMTime) -> [OutputFrame] }` — streaming: outputs for an interval are emitted once its closing unique frame arrives.
- [ ] **Step 1: Write failing tests:**
  - `originalRateCopiesEveryFrame`: 24 frames at 24 fps, `.original`, dedupe on, frames 1,3,5… are repeats → 24 outputs at original PTS; repeats `copy` the preceding unique index.
  - `doubleRate24`: 24 fps all unique, `.double` → 48 outputs/second, odd ones `interpolate(phase: 0.5)`.
  - `fps60From23976`: 23.976 source → output duration 1001/60000; phases in [0,1) and monotonic PTS; count over 10 s within ±1 of 599.
  - `animeOnTwosInterpolatesBetweenDrawings`: 24 fps, every 2nd frame repeat, `.double` → no two consecutive outputs identical; phases are multiples of 0.25.
  - `longHoldInterpolatesOnlyLastInterval`: unique at frames 0 and 10 (rest repeats), `.double` → outputs before frame 9's PTS are `copy(0)`; the ones in [9,10) interpolate with phase from 0 to 0.5.
  - `cutIsNeverInterpolated`: frame 5 is `.cut` → no `interpolate(from: 4, to: 5…)`; times before frame 5 copy frame 4.
  - `variableFrameRateUsesPTS`: PTS jittered ±20 % → output PTS strictly increasing at the target step, phases computed from real PTS.
- [ ] **Step 2:** FAIL.
- [ ] **Step 3:** Implement per the Global Constraints (hold limit, cut rule, NTSC mapping).
- [ ] **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat: output timing scheduler`.

### Task 7: Apple frame interpolator

**Files:**
- Create: `Sources/UpscaleCore/Interpolation/FrameInterpolator.swift`, `Sources/UpscaleCore/Interpolation/AppleFrameInterpolator.swift`
- Test: `Tests/UpscaleCoreTests/AppleFrameInterpolatorTests.swift`

**Interfaces:**
- Produces: `public protocol FrameInterpolator: Sendable { func interpolate(_ a: CVPixelBuffer, _ b: CVPixelBuffer, phases: [Float], sequential: Bool) async throws -> [CVPixelBuffer] }` (RGhA in/out); `public final class AppleFrameInterpolator: FrameInterpolator { init(width: Int, height: Int) throws }` — `VTFrameProcessor` session with `VTFrameRateConversionConfiguration(qualityPrioritization: .quality, revision: .defaultRevision)`, submission mode `.sequential` when `sequential`, else `.random`. Throws `InterpolatorError.unsupported` if `isSupported == false`.
- [ ] **Step 1: Write failing tests:** `midFrameIsBetween`: frame A = white 64×64 square at x=100 on black 640×360; B = same at x=200; phase 0.5 → the bright-pixel centroid x is within 140…160. `phaseCountMatches`: 3 phases → 3 buffers sized 640×360.
- [ ] **Step 2:** FAIL.
- [ ] **Step 3:** Implement with `process(parameters:)` async wrapper; destination buffers from a `CVPixelBufferPool` using `destinationPixelBufferAttributes`.
- [ ] **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat: Apple ML frame interpolation`.

### Task 8: Output settings and input inspection

**Files:**
- Create: `Sources/UpscaleCore/Export/ExportSettings.swift`, `Sources/UpscaleCore/Export/InputInspector.swift`
- Test: `Tests/UpscaleCoreTests/ExportSettingsTests.swift`, `Tests/UpscaleCoreTests/InputInspectorTests.swift`

**Interfaces:**
- Produces:
  - `public enum Codec { case hevc, h264 }`, `public enum Quality { case medium, high, max }`, `public enum ScaleOption: Int { case none = 1, x2 = 2, x4 = 4 }`
  - `public struct ExportSettings { var model: UpscaleModel; var scale: ScaleOption; var frameRate: FrameRateTarget; var dedupe: Bool; var codec: Codec; var quality: Quality }`
  - `public struct OutputPlan { let width: Int; let height: Int; let frameDuration: CMTime; let bitrate: Int; let estimatedBytes: Int64 }`; `ExportSettings.plan(for: InputInfo) throws(PlanError) -> OutputPlan` with `PlanError.tooLarge`, `.h264TooLarge`, `.frameRateNotHigher`.
  - `public struct InputInfo { let url: URL; let width: Int; let height: Int; let fps: Double; let duration: CMTime; let hasAudio: Bool; let isHDR: Bool; let isInterlaced: Bool; let transform: CGAffineTransform }`; `InputInspector.inspect(_ url: URL) async throws(InputError) -> InputInfo` with `InputError.unreadable`, `.noVideo` (messages per Global Constraints); `InputInfo.warnings: [String]`.
- [ ] **Step 1: Write failing tests:** `planFor720pAnimeX2Double` → 2560×1440, frameDuration ≈ 1/47.952, bitrate = 2560·1440·47.952·0.08 (±1 %); `rejects8KOverflow` (1920×1080 ×4 = 7680×4320 OK; 2560×1440 ×4 → `.tooLarge`); `h264LimitedTo4K`; `evenDimensions` (853×480 ×2 → 1706×960; odd results rounded down to even); `inspectsSyntheticVideo` (make a 2 s 320×180 24 fps H.264 file with AVAssetWriter in a temp dir → fields match, `hasAudio == false`); `rejectsNonVideo` (a `.txt` file → `.unreadable`).
- [ ] **Step 2:** FAIL. **Step 3:** Implement (HDR from transfer function `ITU_R_2100_PQ`/`HLG`; interlaced from format description `kCMFormatDescriptionExtension_FieldCount == 2`). **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat: export settings and input inspection`.

### Task 9: Streaming video pipeline

**Files:**
- Create: `Sources/UpscaleCore/Export/VideoPipeline.swift`, `Tests/UpscaleCoreTests/Support/SyntheticVideo.swift`
- Test: `Tests/UpscaleCoreTests/VideoPipelineTests.swift`

**Interfaces:**
- Consumes: Tasks 4–8.
- Produces: `public struct ExportProgress: Sendable { let fraction: Double; let framesPerSecond: Double; let remaining: Duration? }`; `public actor VideoPipeline { init(input: InputInfo, settings: ExportSettings, destination: URL, upscaler: FrameUpscaler? = nil, interpolator: FrameInterpolator? = nil); func run(progress: @Sendable (ExportProgress) -> Void) async throws -> URL }` (injected engines default to the real ones; honours `Task` cancellation). `SyntheticVideo.make(width:height:fps:seconds:audioTracks:transform:onTwos:) async throws -> URL` test helper (moving square, optional sine audio).
- [ ] **Step 1: Write failing tests** (use nearest-neighbour fake upscaler to stay fast, real interpolator):
  - `x2DoubleFps`: 2 s 320×180 24 fps + audio → 640×360, ~48 fps (frame count 96 ±2), duration 2 s ±0.05, 1 audio track.
  - `noAudioSucceeds`, `twoAudioTracksCopied`.
  - `rotationPreserved`: input transform 90° → output video track `preferredTransform` equal.
  - `cancelLeavesNothing`: cancel the task after the first progress callback → throws `CancellationError`, destination folder has no `.partial` and no output.
  - `onTwosUpscalesOnlyUnique`: counting fake upscaler on on-twos input → called ≈ half the frames.
  - `audioInSync`: output audio duration matches video ±1 frame.
- [ ] **Step 2:** FAIL.
- [ ] **Step 3:** Implement: reader (BGRA) → analyzer → upscaler for `.unique/.cut` → scheduler → interpolator for `interpolate` entries (`sequential` when the pair repeats the previous one) → RGhA→BGRA (`vImageConvert_ARGB16FtoARGB8888` with channel permute) → `AVAssetWriterInputPixelBufferAdaptor`; bounded `AsyncStream` buffers of 3 between stages; audio tracks copied in passthrough on a parallel task; temp `.partial` + rename; on error/cancel remove the temp file.
- [ ] **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat: streaming upscale + interpolation pipeline`.

### Task 10: SwiftUI app

**Files:**
- Create: `Sources/IAUpscaling/AppModel.swift`, `Sources/IAUpscaling/Views/ContentView.swift`, `Views/DropZoneView.swift`, `Views/BeforeAfterView.swift`, `Views/SettingsPanel.swift`, `Views/ExportBar.swift`
- Modify: `Sources/IAUpscaling/IAUpscalingApp.swift`
- Test: manual verification (Step 3); UI logic stays thin over `UpscaleCore`, which is unit-tested.

**Interfaces:**
- Consumes: `InputInspector`, `ExportSettings.plan`, `CoreMLUpscaler`, `VideoPipeline`.
- Produces: `@Observable @MainActor final class AppModel { var input: InputInfo?; var settings: ExportSettings; var plan: Result<OutputPlan, PlanError>?; var previewTime: Double; var before: CGImage?; var after: CGImage?; var progress: ExportProgress?; func open(_ url: URL) async; func generatePreview() async; func export(to: URL); func cancel() }`.
- [ ] **Step 1:** Build the layout from the spec mockup (§5): drop zone + "Abrir…", info line, before/after with draggable divider and time slider + "Generar vista", settings (model picker; denoise picker only for *Vídeo real*, mapping Baja/Media/Alta → `generalLow/Medium/High`; scale segmented 2×/4×/No; frames segmented Desactivado/×2/60 fps/120 fps with disabled options; dedupe toggle "Detectar fotogramas repetidos (anime)"; codec, quality), live "→ W×H · fps · ~size" line or the `PlanError` message in red, export bar with progress, fps, remaining time, "Cancelar"; warnings shown as yellow notes.
- [ ] **Step 2:** On finish: `UNUserNotificationCenter` notification + "Mostrar en Finder" (`NSWorkspace.activateFileViewerSelecting`).
- [ ] **Step 3:** Verify: `swift build` clean, then `make app && open build/IAUpscaling.app` (Task 11) — open a synthetic clip, preview, export; UI stays responsive during export; cancel works.
- [ ] **Step 4:** Commit `feat: SwiftUI interface`.

### Task 11: App bundle

**Files:**
- Create: `Resources/Info.plist`, `scripts/make_app.sh`
- Modify: `Makefile` (targets `app`, `test`)

**Interfaces:**
- Produces: `build/IAUpscaling.app` with `Contents/MacOS/IAUpscaling`, `Contents/Resources/Models/*.mlmodelc`, `LSMinimumSystemVersion 26.0`, bundle id `local.iaupscaling.app`, ad-hoc signed.
- [ ] **Step 1:** Script: `swift build -c release`, copy binary, `xcrun coremlcompiler compile Models/X.mlpackage build/.../Resources/Models/`, write plist, `codesign --force --sign - --deep`.
- [ ] **Step 2:** Run `make app` → bundle exists; `codesign --verify build/IAUpscaling.app` exits 0; `open build/IAUpscaling.app` shows the window; `ModelCatalog` finds bundled models (export a synthetic clip from the app).
- [ ] **Step 3:** Commit `build: assemble IAUpscaling.app`.

### Task 12: Benchmark and anime checkpoint (option A)

**Files:**
- Create: `Sources/UpscaleBench/main.swift` (executable target `upscale-bench`), `docs/benchmarks.md`
- Modify: `Package.swift`

**Interfaces:**
- Produces: `swift run -c release upscale-bench <video> --model anime --scale 2 --frames double [--units all|ane|gpu]` → prints throughput (fps) and writes the output video.
- [ ] **Step 1:** Run on a 720p 30 s clip for each compute-unit setting; record fps in `docs/benchmarks.md`; set the fastest as default in `CoreMLUpscaler`.
- [ ] **Step 2:** Tune `repeatThreshold`/`cutThreshold` on a real anime clip from the user; record values.
- [ ] **Step 3:** **Checkpoint with the user:** show the interpolated anime result. If there is visible warping or shimmering edges, RIFE (Core ML) is added in v1 as a second `FrameInterpolator` selectable in the app — that becomes a new plan. If not, v1 is done.
- [ ] **Step 4:** Commit `perf: benchmark and tuned defaults`.
