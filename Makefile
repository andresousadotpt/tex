.PHONY: setup daemon app app-bundle stop-daemon run clean test e2e

VERSION ?= 0.1.0-dev
export VERSION

# One-time per clone: enable the repo git hooks (Conventional Commits check).
setup:
	git config core.hooksPath .githooks
	@echo "git hooks enabled (.githooks)"

daemon:
	$(MAKE) -C daemon build OUT=$(CURDIR)/build/tex

# Bundle only. Agents and CI use this: it never touches a running texd.
app-bundle: daemon
	./app/scripts/bundle.sh

# For humans: bundle, then stop the running texd so the next Tex launch starts the new
# one. Stopping texd ends every pane in it.
app: app-bundle stop-daemon

stop-daemon:
	@if [ -n "$$TEX_PANE" ]; then echo "stop-daemon: running inside a tex pane; this pane ends with texd."; fi
	@./build/tex daemon stop
	@echo "Relaunch Tex to start the new texd."

run: app
	open build/Tex.app

test:
	$(MAKE) -C daemon test

# Throwaway daemon on a temp TEX_SOCKET/TEX_LOG/HOME; needs build/tex (make daemon).
e2e:
	./scripts/dev/e2e.sh

clean:
	rm -rf build
