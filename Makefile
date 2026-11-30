.DEFAULT_GOAL := help

.PHONY: help dev-setup test hash

help:
	@echo "Available targets:"
	@echo "  dev-setup  - Install local development hooks (lint and checksum)"
	@echo "  test       - Run test suite"
	@echo "  hash       - Generate awsconfd.sha256 from awsconfd"

dev-setup:
	./scripts/setup-pre-commit.sh

test:
	bash tests/run-tests.sh

# sha256sum on Linux, shasum on stock macOS.
hash:
	@if command -v sha256sum >/dev/null 2>&1; then \
		sha256sum awsconfd > awsconfd.sha256; \
	else \
		shasum -a 256 awsconfd > awsconfd.sha256; \
	fi
	@echo "Updated awsconfd.sha256"
