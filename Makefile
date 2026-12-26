PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
DESTDIR ?=

SHARDS ?= shards
CRYSTAL ?= crystal
INSTALL ?= install

VERSION := $(shell awk '/^version:/ { print $$2; exit }' shard.yml)
# VERSION is embedded with read_file; isolate Crystal caches by release version.
export CRYSTAL_CACHE_DIR := $(CURDIR)/.crystal-cache/$(VERSION)

BINARY := bin/packager
SOURCES := $(shell find src -name '*.cr')
DISTDIR := dist

.DELETE_ON_ERROR:
.PHONY: all build test install uninstall clean

all: build

build: $(BINARY)

$(BINARY): $(SOURCES) shard.yml shard.lock plugin/skills/packager/SKILL.md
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

clean:
	rm -f $(BINARY)
	rm -rf $(DISTDIR) .crystal-cache
