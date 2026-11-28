.PHONY: help lint lint-sh lint-php lint-yaml install status test-uefi test-bios

help:
	@echo "NetBoot Lab — Operator & Developer Targets"
	@echo "  make lint       Run ShellCheck, PHP syntax check, and YAML validation"
	@echo "  make install    Run automated Ubuntu 24.04 server installer (requires sudo)"
	@echo "  make status     Show live PXE server health summary"
	@echo "  make test-uefi  Launch local QEMU UEFI PXE test client"
	@echo "  make test-bios  Launch local QEMU Legacy BIOS PXE test client"

lint: lint-sh lint-php lint-yaml

lint-sh:
	shellcheck -x scripts/lib/common.sh scripts/*.sh

lint-php:
	php -l web/index.php
	php -l web/api.php

lint-yaml:
	python3 -c "import glob, sys, yaml; files = glob.glob('autoinstall/**/*.example', recursive=True) + glob.glob('configs/**/*.yaml.example', recursive=True) + glob.glob('ansible/**/*.yml', recursive=True) + glob.glob('.github/workflows/*.yml'); [yaml.safe_load(open(f)) for f in files]; print(f'Validated {len(files)} YAML files successfully')"

install:
	sudo ./scripts/install.sh

status:
	sudo ./scripts/status.sh

test-uefi:
	./scripts/test-qemu.sh --arch uefi --mode user

test-bios:
	./scripts/test-qemu.sh --arch bios --mode user
