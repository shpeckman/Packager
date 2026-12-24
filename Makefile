PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
DESTDIR ?=

SHARDS ?= shards
CRYSTAL ?= crystal
INSTALL ?= install

VERSION := $(shell awk '/^version:/ { print $$2; exit }' shard.yml)
# VERSION is embedded with read_file; isolate Crystal caches by release version.
export CRYSTAL_CACHE_DIR := $(CURDIR)/.crystal-cache/$(VERSION)
HOST_ARCH := $(shell uname -m)
RELEASE_ARCH := $(if $(filter amd64 x86_64,$(HOST_ARCH)),x86_64,$(if $(filter aarch64 arm64,$(HOST_ARCH)),arm64,$(HOST_ARCH)))

BINARY := bin/packager
SOURCES := $(wildcard src/*.cr src/packager/*.cr)
DISTDIR := dist
RELEASE_ROOT := $(DISTDIR)/release
RELEASE_BINARY := $(RELEASE_ROOT)/packager
RELEASE_ARCHIVE := $(DISTDIR)/packager-linux-$(RELEASE_ARCH).tar.gz

.DELETE_ON_ERROR:
.PHONY: all build test install uninstall release clean

all: build

build: $(BINARY)

$(BINARY): $(SOURCES) shard.yml shard.lock SKILL.md
	$(SHARDS) install
	$(SHARDS) build --release

test:
	$(SHARDS) install
	$(CRYSTAL) spec
	sh -n install.sh

install: $(BINARY)
	$(INSTALL) -d "$(DESTDIR)$(BINDIR)"
	$(INSTALL) -m 0755 $(BINARY) "$(DESTDIR)$(BINDIR)/packager"

uninstall:
	rm -f "$(DESTDIR)$(BINDIR)/packager"

release: test $(RELEASE_ARCHIVE).sha256 $(DISTDIR)/install.sh
	@printf 'Release assets ready in %s (packager %s, Linux %s)\n' "$(DISTDIR)" "$(VERSION)" "$(RELEASE_ARCH)"

$(RELEASE_BINARY): $(SOURCES) shard.yml shard.lock SKILL.md
	$(SHARDS) install
	$(INSTALL) -d "$(RELEASE_ROOT)"
	$(CRYSTAL) build --release src/packager.cr -o "$(RELEASE_BINARY)"

$(RELEASE_ARCHIVE): $(RELEASE_BINARY) README.md LICENSE install.sh
	$(INSTALL) -m 0644 README.md LICENSE "$(RELEASE_ROOT)/"
	$(INSTALL) -m 0755 install.sh "$(RELEASE_ROOT)/install.sh"
	"$(RELEASE_BINARY)" schema --output "$(RELEASE_ROOT)/packager.schema.json"
	env -u TAR_OPTIONS -u GZIP -u ZIPOPT -u UNZIP -u ZIPINFO TZ=UTC LC_ALL=C \
		tar --sort=name --format=gnu --mtime=@946684800 --owner=0 --group=0 --numeric-owner -czf "$@" -C "$(RELEASE_ROOT)" packager README.md LICENSE install.sh packager.schema.json

$(RELEASE_ARCHIVE).sha256: $(RELEASE_ARCHIVE)
	cd "$(DISTDIR)" && sha256sum "$(notdir $(RELEASE_ARCHIVE))" > "$(notdir $(RELEASE_ARCHIVE)).sha256"

$(DISTDIR)/install.sh: install.sh
	$(INSTALL) -D -m 0755 install.sh "$@"

clean:
	rm -f $(BINARY)
	rm -rf $(DISTDIR) .crystal-cache
