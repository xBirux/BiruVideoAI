.PHONY: build test models app dmg dmg-test readme-images readme-images-test

build:
	swift build

test:
	swift test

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
