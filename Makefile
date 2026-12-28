.DEFAULT_GOAL := help
DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
export DEVELOPER_DIR
export VERSION

MODULE_CACHE := .build/module-cache
SOURCES := $(wildcard Sources/*.swift)
TEST_SOURCES := $(wildcard Tests/*Tests.swift)
TEST_BINS := $(patsubst Tests/%.swift,.build/tests/%,$(TEST_SOURCES))
BENCHMARK := .build/ImagePreviewBenchmark
ARCH := $(shell uname -m)
SWIFTC := xcrun --sdk macosx swiftc
SWIFT_FLAGS := -parse-as-library -swift-version 5 -target "$(ARCH)-apple-macos26.0" -module-cache-path "$(MODULE_CACHE)"

.PHONY: help build run test benchmark release release-check release-verify
help:
	@echo 'make build                         Build and verify the locally signed app'
	@echo 'make run                           Build, verify and open the local app'
	@echo 'make test                          Run the Swift test suites on disposable fixtures'
	@echo 'make benchmark                     Measure folder listing and thumbnail delivery'
	@echo 'make release                       Publish the next patch after the highest local or origin vX.Y.Z tag'
	@echo '                                   The first release takes the version of the Xcode project'
	@echo 'make release VERSION=X.Y.Z         Publish a specific version from this Mac'
	@echo 'make release-check VERSION=X.Y.Z   Test and sign locally without publishing'
	@echo 'make release-verify VERSION=X.Y.Z  Verify the current public update'

build:
	@Scripts/build-local.sh

run:
	@Scripts/build-local.sh --run

# The suites compile the sources without Sparkle, so the updater is left out of them.
test: $(TEST_BINS)
	@set -e; for suite in $(TEST_BINS); do "./$$suite"; done

.build/tests/%: Tests/%.swift $(SOURCES) Makefile
	mkdir -p "$(@D)"
	$(SWIFTC) $(SWIFT_FLAGS) -D IMAGE_PREVIEW_TESTING $(SOURCES) "$<" -o "$@"

benchmark: $(BENCHMARK)
	python3 Scripts/benchmark.py "$(BENCHMARK)"

$(BENCHMARK): Tests/Performance.swift Sources/BrowserIO.swift Makefile
	mkdir -p "$(@D)"
	$(SWIFTC) $(SWIFT_FLAGS) -O -whole-module-optimization $(filter %.swift,$^) -o "$@"

release:
	@Scripts/release.sh local "$$VERSION"

release-check:
	@Scripts/release.sh prepare "$$VERSION"

release-verify:
	@Scripts/release.sh verify "$$VERSION"
