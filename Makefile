# Makefile for kindle-storage-filler (KindleFill.app + CLI helpers)
# SPDX-License-Identifier: MIT

BREW_PREFIX := $(shell brew --prefix)
LIBMTP_PREFIX := $(shell brew --prefix libmtp 2>/dev/null || brew --prefix)
CFLAGS := -O2 -std=c11 -Wall -Wextra -Werror \
          -I$(LIBMTP_PREFIX)/include -I$(BREW_PREFIX)/include -I$(BREW_PREFIX)/include/libmtp
LDFLAGS := -L$(LIBMTP_PREFIX)/lib -L$(BREW_PREFIX)/lib -lmtp

TOOLS := kindlefill kindleclean kindlels
# scripts/generate_icon.swift is left out: swift-format joins its shebang with the next line.
SWIFT_SOURCES := app/Sources tests/test_event_parser.swift
BUILD_DIR := build

.PHONY: all cli app test audit format lint clean help

all: app

help:
	@echo "Targets:"
	@echo "  make app    - Build CLI tools and macOS KindleFill.app (default)"
	@echo "  make cli    - Build only the C CLI tools in build/"
	@echo "  make test   - Compile and run pure-C unit tests + CLI smoke tests"
	@echo "  make audit  - Run privacy, secret, and repo hygiene audit"
	@echo "  make format - Format Swift sources with swift-format"
	@echo "  make lint   - Check Swift sources with swift-format"
	@echo "  make clean  - Remove build/ artifacts"

cli: $(addprefix $(BUILD_DIR)/,$(TOOLS))

$(BUILD_DIR)/%: mtp-core/%.c mtp-core/kindle_common.h mtp-core/kindle_mtp.h mtp-core/kindle_ums.h
	@mkdir -p $(BUILD_DIR)
	cc $(CFLAGS) $< -o $@ $(LDFLAGS)

app:
	@bash scripts/build_app.sh

test: cli
	@mkdir -p $(BUILD_DIR)/.module-cache
	cc -O2 -std=c11 -Wall -Wextra -Werror tests/test_kindle_common.c -o $(BUILD_DIR)/test_kindle_common
	./$(BUILD_DIR)/test_kindle_common
	@echo "==> Running Swift event parser tests..."
	CLANG_MODULE_CACHE_PATH=$(CURDIR)/$(BUILD_DIR)/.module-cache \
	  swiftc -parse-as-library -module-cache-path $(CURDIR)/$(BUILD_DIR)/.module-cache \
	  app/Sources/Models.swift tests/test_event_parser.swift -o $(BUILD_DIR)/test_event_parser
	./$(BUILD_DIR)/test_event_parser
	@echo "==> Running CLI smoke & validation tests..."
	./$(BUILD_DIR)/kindlefill --version
	./$(BUILD_DIR)/kindlefill --help >/dev/null 2>&1
	./$(BUILD_DIR)/kindleclean --version
	./$(BUILD_DIR)/kindleclean --help >/dev/null 2>&1
	./$(BUILD_DIR)/kindlels --version
	./$(BUILD_DIR)/kindlels --help >/dev/null 2>&1
	@./$(BUILD_DIR)/kindlefill --target-mb 5 --machine-output 2>/dev/null | grep -q "EVENT:ERROR"
	@./$(BUILD_DIR)/kindlefill --chunk-mb 9999 --machine-output 2>/dev/null | grep -q "EVENT:ERROR"
	@./$(BUILD_DIR)/kindlefill --mount / --machine-output 2>/dev/null | grep -q "EVENT:ERROR"
	@./$(BUILD_DIR)/kindleclean --mount / --machine-output 2>/dev/null | grep -q "EVENT:ERROR"
	@./$(BUILD_DIR)/kindlels --mount / --machine-output 2>/dev/null | grep -q "EVENT:ERROR"
	@./$(BUILD_DIR)/kindlels --mount /tmp --machine-output 2>/dev/null | grep -q "EVENT:ERROR"
	@./$(BUILD_DIR)/kindlefill --machine-output --mount 2>/dev/null | grep -q "Missing value for --mount"
	@./$(BUILD_DIR)/kindleclean --machine-output --mtp --mount /Volumes/Kindle 2>/dev/null | grep -q "cannot be used together"
	@./$(BUILD_DIR)/kindlels --machine-output --bogus 2>/dev/null | grep -q "Unknown option"
	@echo "All tests passed."

audit:
	python3 scripts/audit.py .

format:
	xcrun swift-format format --in-place --recursive $(SWIFT_SOURCES)

lint:
	xcrun swift-format lint --strict --recursive $(SWIFT_SOURCES)

clean:
	rm -rf $(BUILD_DIR)
