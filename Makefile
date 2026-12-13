.PHONY: build test bench models app dmg dmg-test readme-images readme-images-test

# SwiftPM's build cache lives outside the project: the project folder is synced by a
# cloud drive, which must not upload (or trip over) hundreds of MB of build products.
export SWIFT_SCRATCH ?= $(HOME)/Library/Caches/BiruVideoAI/swiftpm

build:
	swift build --scratch-path "$(SWIFT_SCRATCH)"

test:
	swift test --scratch-path "$(SWIFT_SCRATCH)"

# make bench ARGS="clip.mp4 --model anime --scale 2" (see docs/desarrollo.md)
bench:
	swift run -c release --scratch-path "$(SWIFT_SCRATCH)" upscale-bench $(ARGS)

models:
	[ -x tools/.venv/bin/python ] || uv venv tools/.venv --python 3.11
	uv pip install --python tools/.venv/bin/python -r tools/requirements.txt
	tools/.venv/bin/python tools/convert_models.py

app:
	scripts/make_app.sh

dmg: app
	scripts/make_dmg.sh

# Signing/notarization branches of make_dmg.sh, with security/codesign/xcrun shimmed.
dmg-test: app
	scripts/tests/test_make_dmg.sh

# README pictures in docs/images/ from a video: make readme-images VIDEO=<vídeo>
readme-images: app
	scripts/readme_images.sh "$(VIDEO)"

# Capture loop of readme_images.sh (retries, cleanup, failures) with open/screencapture shimmed.
readme-images-test:
	scripts/tests/test_readme_images.sh
