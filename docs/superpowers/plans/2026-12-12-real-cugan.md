# Real-CUGAN Anime Model Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Real-CUGAN (conservative) the app's "Anime" model, as native 2× and 4× Core ML models, and keep AnimeV3 as "Anime (suave)".

**Architecture:** `tools/convert_models.py` gains a Real-CUGAN path that produces `Models/AnimeCUGAN2x.mlpackage` and `Models/AnimeCUGAN4x.mlpackage`. `UpscaleModel` gains `.animeSoft`. A model's file and native scale now depend on the requested output scale. `CoreMLUpscaler` writes directly when native scale == output scale, and keeps the 4×→Lanczos path otherwise.

**Tech Stack:** Swift 6.4, Core ML, Swift Testing; Python 3.11 (uv), torch 2.7.0, coremltools 9.0, spandrel (pinned).

**Spec:** docs/superpowers/specs/2026-12-12-real-cugan-design.md

## Global Constraints
- Model I/O contract: input `input` fp16 (1,3,256,256) RGB 0…1 → output `output` fp16 (1,3,256·s,256·s); PSNR Core ML vs PyTorch > 40 dB on a real image tile.
- Weights: `https://huggingface.co/spaces/mayhug/Real-CUGAN/resolve/main/weights/up2x-latest-conservative.pth`, SHA-256 `6cfe3b2368…de93` (full hash from the spike: verify on download and pin the full value); `up4x-latest-conservative.pth`, same folder, pin its SHA-256 on first download. Load with `torch.load(weights_only=True)`.
- Spike reference (working 2× conversion, incl. the negative-`F.pad` → slicing shim and the in-model reflect-pad wrapper): `/private/tmp/claude-501/s/922690381934/scratchpad/modelspike/scripts/convert.py`. Spike venv with spandrel 0.4.2: `/private/tmp/claude-501/s/922690381934/scratchpad/modelspike/venv`.
- Fallback rule: if `up4x` cannot be converted with PSNR > 40 dB, or its per-tile ANE time is > 3× the 2× model's, `.anime` at ×4 uses `AnimeV3` instead (documented in README and docs/benchmarks.md).
- UI strings in Spanish. Model picker: "Anime", "Anime (suave)", "Vídeo real". `defaultDedupe` is true for both anime models.
- `--check-models` must list every model file the app can load and exit 0 from the built `.app`.
- `make test` pristine (no warnings); `make app` succeeds.
- Commit trailer: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus
- 4× model asked for ×2 (Anime suave, Vídeo real): output identical in behaviour to before (Lanczos path) — no regression.
- Native 2× model: output dimensions exactly 2·w × 2·h for odd/even even-rounded sizes; tiles stitched without seams (stitch test with a fake 2× runner).
- Real-CUGAN tile seams on flat colour: tiled vs full-frame PyTorch difference on a real frame stays small and shows no block pattern.
- Preview renderer caches per (model, factor) — switching Anime ↔ Anime (suave) must not reuse the wrong upscaler.
- Saved/default settings using raw value "anime" now load Real-CUGAN; "Anime (suave)" round-trips.

---

### Task 1: Convert Real-CUGAN 2× and 4× to Core ML

**Files:**
- Modify: `tools/convert_models.py`, `tools/requirements.txt` (add pinned `spandrel==0.4.2`), `tools/README.md`, `Makefile` (only if the models target needs it)
- Create: `Models/AnimeCUGAN2x.mlpackage`, `Models/AnimeCUGAN4x.mlpackage` (or note fallback), `Models/LICENSE-Real-CUGAN.txt` (MIT text, © 2022 bilibili — copy from the official repo licence)

**Interfaces:**
- Produces: `Models/AnimeCUGAN2x.mlpackage` (256→512) and `Models/AnimeCUGAN4x.mlpackage` (256→1024), same input/output names as existing models.

- [ ] **Step 1:** Port the spike's Real-CUGAN conversion into `tools/convert_models.py` (download with SHA-256 check into `tools/weights/`, spandrel load, pad shim, wrapper keeping the model's own padding so 256→256·s holds exactly). The existing AnimeV3/General outputs must be byte-for-byte unaffected (don't regenerate them unless the script requires; if it does, verify PSNR unchanged).
- [ ] **Step 2:** Convert 2×; PSNR check on a real tile (use a frame PNG from `build/prueba-anime/modelos/` sources or the spike's `frames/`) and a noise tile — both > 40 dB.
- [ ] **Step 3:** Convert 4× (`UpCunet4x` has its own crop/pad logic — adapt the wrapper). PSNR > 40 dB. Measure per-tile ANE time for 2× and 4× with the spike's `bench` harness (`/private/tmp/claude-501/s/922690381934/scratchpad/modelspike/bench`, see `scripts/bench.swift`). Apply the fallback rule if needed.
- [ ] **Step 4:** Seam check: on one real 624×480 frame, compare tiled Core ML (app tiling: 256 tile, 16 overlap, hard crop at mid-overlap) vs full-frame PyTorch for 2×; report PSNR and max deviation along tile seams vs elsewhere.
- [ ] **Step 5:** Add the MIT licence file, update `tools/README.md`. Commit.

### Task 2: App support for native-scale models and the new picker

**Files:**
- Modify: `Sources/UpscaleCore/Upscale/ModelCatalog.swift`, `Sources/UpscaleCore/Upscale/CoreMLUpscaler.swift`, `Sources/UpscaleCore/Export/ExportSettings.swift`, `Sources/IAUpscaling/Views/SettingsPanel.swift`, `Sources/IAUpscaling/PreviewRenderer.swift`, `Sources/IAUpscaling/SelfTest.swift`, `Sources/UpscaleBench/main.swift`, `scripts/make_app.sh` (licence copy), `README.md`, `docs/benchmarks.md`
- Test: `Tests/UpscaleCoreTests/` (upscaler + catalog + settings tests)

**Interfaces:**
- `UpscaleModel` cases: `anime` (Real-CUGAN), `animeSoft` (AnimeV3), `generalLow`, `generalMedium`, `generalHigh`.
- `UpscaleModel.file(forScale: Int) -> (fileName: String, nativeScale: Int)` — anime: 2→("AnimeCUGAN2x",2), 4→("AnimeCUGAN4x",4) (or the fallback); others: (current file, 4).
- `UpscaleModel.allModelFiles: [String]` — every distinct file name (for `--check-models`).
- `ModelCatalog.url(fileName:)` (keep `url(for:)` only if still useful).
- `CoreMLUpscaler(model:outputScale:computeUnits:)` picks the file for `outputScale`; `init(runner:outputScale:modelScale:)` with `modelScale ∈ {2,4}`, `modelScale >= outputScale`. Validate the loaded model's output shape equals 256·modelScale and throw a clear error otherwise.
- `upscale-bench --model anime|anime-soft|general-low|general-medium|general-high`.

- [ ] **Step 1: Failing tests:** (a) fake runner with modelScale 2, outputScale 2 on a 300×170 BGRA frame → 600×340 output and stitched content matches the expected pattern (mirror the existing ×4 stitch test); (b) existing ×4→×2 Lanczos test still passes with `modelScale: 4, outputScale: 2`; (c) real `.anime` ×2 and ×4 upscalers load and produce 2·/4· sized output; (d) `.animeSoft` behaves exactly like the old `.anime`; (e) `defaultDedupe` true for `.anime` and `.animeSoft`; switching between them keeps the user's dedupe choice, switching to/from Vídeo real resets it.
- [ ] **Step 2:** Implement catalog/upscaler/settings changes; run tests.
- [ ] **Step 3:** UI picker (three options), PreviewRenderer cache keyed by (model, factor) still correct, SelfTest `--check-models` iterates `allModelFiles`, bench flag, `make_app.sh` copies `LICENSE-Real-CUGAN.txt`.
- [ ] **Step 4:** README (models section, licences) and docs/benchmarks.md (new per-tile and projected numbers from Task 1; mark that they come from the bench harness, not a full export).
- [ ] **Step 5:** `make test` pristine, `make app`, `build/IAUpscaling.app/Contents/MacOS/IAUpscaling --check-models` exit 0, `--selftest-export` with the default (Anime ×2) on a synthetic clip succeeds. Commit.
