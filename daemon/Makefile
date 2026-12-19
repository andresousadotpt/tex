# tex daemon + CLI.
#
#   make build [OUT=path] [VERSION=x]  → the `tex` binary (default ../build/tex)
#   make test                          → go test ./... (CI adds GOFLAGS=-race)
#   make vulncheck                     → govulncheck ./...
#
# libghostty-vt (the C/Zig library behind go.mitchellh.com/libghostty) is
# built once with CMake + Zig into .build/libghostty and linked statically.

OUT ?= $(abspath ../build/tex)
VERSION ?= 0.1.0-dev

# Follow whatever go.mod pins, so dependency bumps rebuild the C library too.
LIBGHOSTTY_VERSION := $(shell go list -m -f '{{.Version}}' go.mitchellh.com/libghostty)
LIBGHOSTTY_SRC := $(shell go env GOMODCACHE)/go.mitchellh.com/libghostty@$(LIBGHOSTTY_VERSION)

BUILD_DIR := $(CURDIR)/.build
GHOSTTY_BUILD := $(BUILD_DIR)/libghostty-$(LIBGHOSTTY_VERSION)
GHOSTTY_ZIG_OUT := $(GHOSTTY_BUILD)/_deps/ghostty-src/zig-out
STAMP := $(GHOSTTY_BUILD)/.ghostty-built

# Keep Zig's caches inside the repo so the build never writes to $HOME.
export ZIG_GLOBAL_CACHE_DIR ?= $(BUILD_DIR)/zig-global-cache
export ZIG_LOCAL_CACHE_DIR ?= $(BUILD_DIR)/zig-local-cache
export PKG_CONFIG_PATH := $(GHOSTTY_ZIG_OUT)/lib/pkgconfig
export CGO_ENABLED := 1

LDFLAGS := -s -w -X tex/internal/proto.DaemonVersion=$(VERSION)

.PHONY: build test vet vulncheck libghostty print-pkg-config-path clean

build: $(STAMP)
	@mkdir -p $(dir $(OUT))
	go build -trimpath -ldflags '$(LDFLAGS)' -o $(OUT) ./cmd/tex

test: $(STAMP)
	go test -count=1 ./...

vet: $(STAMP)
	go vet ./...

vulncheck: $(STAMP)
	govulncheck ./...

libghostty: $(STAMP)

print-pkg-config-path:
	@echo $(PKG_CONFIG_PATH)

$(LIBGHOSTTY_SRC)/CMakeLists.txt:
	go mod download go.mitchellh.com/libghostty

$(STAMP): $(LIBGHOSTTY_SRC)/CMakeLists.txt
	cmake -S $(LIBGHOSTTY_SRC) -B $(GHOSTTY_BUILD) -DCMAKE_BUILD_TYPE=Release
	cmake --build $(GHOSTTY_BUILD)
	@touch $(STAMP)

clean:
	rm -rf $(BUILD_DIR)
