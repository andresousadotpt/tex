.PHONY: setup daemon app run clean test e2e

VERSION ?= 0.1.0-dev
export VERSION

# One-time per clone: enable the repo git hooks (Conventional Commits check).
setup:
	git config core.hooksPath .githooks
	@echo "git hooks enabled (.githooks)"

daemon:
	$(MAKE) -C daemon build OUT=$(CURDIR)/build/tex

app: daemon
	./app/scripts/bundle.sh

run: app
	open build/Tex.app

test:
	$(MAKE) -C daemon test

# Throwaway daemon on a temp TEX_SOCKET/TEX_LOG/HOME; needs build/tex (make daemon).
e2e:
	./scripts/dev/e2e.sh

clean:
	rm -rf build
