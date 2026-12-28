DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
export DEVELOPER_DIR

APP := .build/Image Preview.app
CONTENTS := $(APP)/Contents
BINARY := $(CONTENTS)/MacOS/Image Preview
MODULE_CACHE := .build/module-cache
SOURCES := $(wildcard Sources/*.swift)
TEST_SOURCES := $(wildcard Tests/*Tests.swift)
TEST_BINS := $(patsubst Tests/%.swift,.build/tests/%,$(TEST_SOURCES))
BENCHMARK := .build/ImagePreviewBenchmark
ARCH := $(shell uname -m)
SWIFTC := xcrun --sdk macosx swiftc
SWIFT_FLAGS := -parse-as-library -swift-version 5 -target "$(ARCH)-apple-macos26.0" -module-cache-path "$(MODULE_CACHE)"

.PHONY: build run test benchmark

build:
	mkdir -p "$(CONTENTS)/MacOS" "$(CONTENTS)/Resources"
	cp Sources/Info.plist "$(CONTENTS)/Info.plist"
	cp Sources/AppIcon.icns "$(CONTENTS)/Resources/AppIcon.icns"
	rsync -a --delete --exclude "*.md" Samples/ "$(CONTENTS)/Resources/Samples/"
	$(SWIFTC) $(SWIFT_FLAGS) -O -whole-module-optimization $(SOURCES) -o "$(BINARY)"
	codesign --force --sign - "$(APP)"
	codesign --verify --strict "$(APP)"

run: build
	open "$(APP)"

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
