.PHONY: daemon app run clean test e2e

VERSION ?= 0.1.0-dev
export VERSION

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
