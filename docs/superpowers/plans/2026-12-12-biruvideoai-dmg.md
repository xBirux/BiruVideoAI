# BiruVideoAI: Branding and DMG Installer — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship the app as **BiruVideoAI**: a Liquid Glass app icon (concept B, "Play") and a signed, notarized drag-to-Applications DMG, built by `make dmg`.

**Architecture:**
- The visible name, bundle ID and version change in `Resources/Info.plist` and `scripts/make_app.sh`.
- The icon is an Icon Composer package (`Resources/AppIcon.icon`) that `actool` compiles into `Assets.car` and `AppIcon.icns`.
- `scripts/make_dmg.sh` does three things:
  1. signs with Developer ID and the hardened runtime, or falls back to ad-hoc signing with a loud warning;
  2. builds the DMG with `dmgbuild`, using `tools/dmg_settings.py`;
  3. notarizes and staples, when the `BiruVideoAI` keychain profile exists.

**Tech Stack:** Bash, Xcode 27 (`actool`, `iconutil`, `codesign`, `notarytool`, `stapler`), `hdiutil`, Python `dmgbuild` in `tools/.venv` (via uv), SVG artwork.

**Spec:** `docs/superpowers/specs/2026-12-12-biruvideoai-dmg-design.md`

## Global Constraints
- **Name and identity:**
  - The visible name is `BiruVideoAI` everywhere the user sees it: the `.app`, executable, window title, menu/About, DMG and volume.
  - Bundle ID: `com.biruvideoai.app`. Version `1.0.0`, build `1`.
- **Internal names are unchanged.** Swift module and target names stay as they are (`IAUpscaling`, `UpscaleCore`, `IAUpscalingTests`).
- **Temp directories** become `BiruVideoAIPreview`, `BiruVideoAIModels` and `BiruVideoAIDemo`.
- **Icon** follows concept B:
  - a violet (≈ #4A2FBF) gradient squircle;
  - a white rounded play triangle;
  - a fading pixel trail to the left of the triangle;
  - a gold (≈ #F2C94C) four-point sparkle at the top right.
  
  It is Liquid Glass, with light, dark and tinted variants handled by the system, plus an `.icns`.
- **DMG:**
  - file `build/BiruVideoAI-1.0.dmg`, volume name `BiruVideoAI`;
  - window about 640×400 with a background image at @1x and @2x;
  - the app on the left, an arrow, and an `Applications` link on the right;
  - a volume icon;
  - compressed (`UDZO` or `ULFO`).
- **Signing:**
  - If `security find-identity -v -p codesigning` lists a `Developer ID Application` identity, sign with `--options runtime --timestamp`, then notarize with `xcrun notarytool submit --keychain-profile BiruVideoAI --wait` and staple.
  - Otherwise sign ad-hoc and print a warning in Spanish: "solo funcionará en este Mac".
  - If the profile is missing, skip notarization and print a warning in Spanish.
- **Never** type passwords, create certificates or store credentials. Those are the user's own steps.
- No Finder or UI scripting. All paths must be quoted: the project path contains spaces and `@`.
- `make test` stays pristine and `make app` succeeds. Commits carry the trailer `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus
- **No Developer ID certificate on this Mac (today's state).** `make dmg` must still produce a working DMG and say clearly that it only works on this Mac. Nothing may fail halfway.
- **Hardened runtime.** It must not break Core ML model loading, the open/save panels, AVFoundation or notifications. Run `--check-models` and `--selftest-preview` on the runtime-signed app.
- **Re-running `make dmg`** must not fail on these leftovers, and must leave no mounted volumes behind:
  - an existing DMG;
  - a still-mounted `BiruVideoAI` volume;
  - a stale `.app`.
- **Paths with spaces and `@`** in the project folder must not break `actool`, `codesign`, `dmgbuild` or `hdiutil`.
- **The icon must read well at 16–32 px.** The Dock, Finder list and menu sizes must still show a play triangle.

---

### Task 1: Rename to BiruVideoAI

**Files:**
- Modify: `Resources/Info.plist`, `scripts/make_app.sh`, `Sources/IAUpscaling/IAUpscalingApp.swift` (window title), `Sources/IAUpscaling/PreviewClip.swift`, `Sources/UpscaleCore/Upscale/ModelCatalog.swift`, `Sources/IAUpscaling/UIDemo.swift`
- Also modify any other user-visible "IAUpscaling" string, found with `grep -rn IAUpscaling Sources`. Exclude `import` lines and type names.

**Interfaces:**
- Produces: `build/BiruVideoAI.app` with `Contents/MacOS/BiruVideoAI`, used by Tasks 2 and 3.

- [ ] **Step 1: Update `Info.plist`.**
  - `CFBundleName` and `CFBundleDisplayName` = `BiruVideoAI`; `CFBundleExecutable` = `BiruVideoAI`.
  - `CFBundleIdentifier` = `com.biruvideoai.app`.
  - `CFBundleShortVersionString` = `1.0.0`; `CFBundleVersion` = `1`.
  - Add `NSHumanReadableCopyright` = `© 2026 BiruVideoAI`.
- [ ] **Step 2: Update `make_app.sh`.** It assembles `build/BiruVideoAI.app` and copies the SwiftPM `IAUpscaling` binary to `Contents/MacOS/BiruVideoAI`. It also removes a stale `build/IAUpscaling.app`.
- [ ] **Step 3: Rename the visible strings and the temp directory names** as listed in the Global Constraints. Fix any test that hardcodes the old temp names.
- [ ] **Step 4: Verify.**
  - Run `make test`. Expected: all pass, 0 warnings.
  - Run `make app`.
  - Run `plutil -extract CFBundleIdentifier raw build/BiruVideoAI.app/Contents/Info.plist`. Expected: `com.biruvideoai.app`.
  - Run `build/BiruVideoAI.app/Contents/MacOS/BiruVideoAI --check-models`. Expected: exit 0.
  - Run `grep -rn '"IAUpscaling' Sources`. Expected: no user-visible hits.
- [ ] **Step 5: Commit.** Message: `feat: rename the app to BiruVideoAI (com.biruvideoai.app, 1.0.0)`

### Task 2: Liquid Glass app icon (concept B)

**Files:**
- Create: `Resources/AppIcon.icon/icon.json`, `Resources/AppIcon.icon/Assets/*.svg` (layers: play, pixel trail, sparkle)
- Create: `Resources/Brand/biruvideoai-mark.svg` (flat master of the mark, reused by Task 3)
- Modify: `scripts/make_app.sh`, `Resources/Info.plist` (`CFBundleIconName` = `AppIcon`, `CFBundleIconFile` = `AppIcon`)

**Interfaces:**
- Produces: `Resources/Brand/biruvideoai-mark.svg`, and `AppIcon.icns` inside the app's Resources, which Task 3 reuses for the volume icon.

- [ ] **Step 1: Author the `.icon` package.**
  - Follow the format of Xcode's template at `/Applications/Xcode.app/Contents/Developer/Library/Xcode/Templates/File Templates/MultiPlatform/Resource/Icon Composer Icon.xctemplate/___FILEBASENAME___.icon/icon.json`.
  - `fill` is a violet gradient. Groups or layers point at `Assets/*.svg`, with glass enabled on the foreground layers.
  - Use 1024×1024 canvas SVGs.
- [ ] **Step 2: Compile the icon in `make_app.sh`.**
  - Command: `xcrun actool Resources/AppIcon.icon --compile "$APP/Contents/Resources" --app-icon AppIcon --platform macosx --minimum-deployment-target 26.0 --output-partial-info-plist <tmp>`.
  - Fail the build if `Assets.car` or `AppIcon.icns` is missing.
- [ ] **Step 3: Verify the result.**
  - Run `make app`.
  - Extract previews: `iconutil -c iconset` on the built `AppIcon.icns`, into `build/brand-shots/`, at 16, 32, 128 and 512 px.
  - Run `qlmanage -t -s 512 -o build/brand-shots build/BiruVideoAI.app`.
  - Look at the PNGs. The play triangle must read at 16 px, and nothing may be clipped.
  - Iterate until it looks right.
- [ ] **Step 4: Run `make test`.** Expected: still pristine.
- [ ] **Step 5: Commit.** Message: `feat: BiruVideoAI Liquid Glass app icon`

### Task 3: Signed, notarized DMG via `make dmg`

**Files:**
- Create: `scripts/make_dmg.sh`, `tools/dmg_settings.py`, `Resources/DMG/background.svg`, `Resources/DMG/background.png`, `Resources/DMG/background@2x.png` (rendered and committed; the render command is documented in the script header)
- Create: `Resources/BiruVideoAI.entitlements`, only if the hardened runtime needs one (justify it in a comment)
- Modify: `Makefile` (target `dmg: app` → `scripts/make_dmg.sh`), `tools/requirements.txt` or a separate `tools/requirements-dmg.txt` (`dmgbuild`), `.gitignore` if needed

**Interfaces:**
- Consumes: `build/BiruVideoAI.app` and `AppIcon.icns` from Tasks 1 and 2.

- [ ] **Step 1: Background art.** At 640×400, in the app's dark indigo palette, show a soft arrow from the app slot at about (160, 200) to the Applications slot at about (480, 200), plus a small caption: "Arrastra BiruVideoAI a Aplicaciones". Render @1x and @2x PNGs.
- [ ] **Step 2: `tools/dmg_settings.py` for `dmgbuild`.** Set the following:
  - files: the app;
  - a symlink `Applications` → `/Applications`;
  - `icon_locations` matching the art;
  - the background;
  - `icon_size` 128;
  - the window rect;
  - `badge_icon` or volume icon: `AppIcon.icns`;
  - format `ULFO` (macOS 10.11+) or `UDZO`;
  - hide the toolbar and sidebar.
- [ ] **Step 3: `scripts/make_dmg.sh`.** In order:
  1. Install `dmgbuild` into `tools/.venv` with uv if it is missing.
  2. Detect a Developer ID identity.
  3. Re-sign the app's nested code and then the app, with the hardened runtime when using Developer ID; ad-hoc otherwise.
  4. Run `codesign --verify --deep --strict`.
  5. Detach any mounted `/Volumes/BiruVideoAI`, then remove the old DMG.
  6. Run `dmgbuild`.
  7. Sign the DMG when using Developer ID.
  8. If the `BiruVideoAI` notary profile exists (`xcrun notarytool history --keychain-profile BiruVideoAI` succeeds), submit with `--wait`, then run `xcrun stapler staple` on the DMG and `spctl -a -t open --context context:primary-signature -v`.
  9. Print a Spanish summary: the path, the signing mode, whether it was notarized, and the next step for the user if anything was skipped.
- [ ] **Step 4: Verify on this Mac, which has no Developer ID today.**
  - Run `make dmg`. Expected: the DMG exists, plus the clear "solo funcionará en este Mac" warning.
  - Run `hdiutil attach -nobrowse -readonly` and list the volume. Expected: `BiruVideoAI.app`, an `Applications` symlink, the `.background` images, `.VolumeIcon.icns` and `.DS_Store`. Then detach.
  - Copy the app from the mounted DMG to a scratch folder. There, run `--check-models` and `--selftest-preview` on a synthetic clip made with `upscale-bench --make-clip`. Both must exit 0.
  - Run `make dmg` a second time. Expected: no failure.
  - Check that no volume is left mounted.
  - Test the hardened runtime by forcing `--options runtime` on an ad-hoc signature through a script flag. Then run the same app checks.
- [ ] **Step 5: Commit.** Message: `feat: make dmg builds a signed (and notarizable) BiruVideoAI installer`
