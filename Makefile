.PHONY: build test models

build:
	swift build

test:
	swift test

models:
	[ -x tools/.venv/bin/python ] || uv venv tools/.venv --python 3.11
	uv pip install --python tools/.venv/bin/python -r tools/requirements.txt
	tools/.venv/bin/python tools/convert_models.py
