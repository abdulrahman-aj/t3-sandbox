# For working on this repo. Users run the t3-sandbox command (bin/).
PREFIX ?= $(HOME)/.local
DISTRO ?= images:debian/13

.PHONY: help install check test-host

help:
	@printf '%s\n' \
	  'make install     Install t3-sandbox into PREFIX (default ~/.local; DESTDIR too)' \
	  'make check       Lint the scripts' \
	  'make test-host   Test host setup in a throwaway VM (DISTRO=images:debian/13)'

# Copies, so the installed command doesn't change under a running sandbox
# when this checkout does.
install:
	install -Dm755 bin/t3-sandbox $(DESTDIR)$(PREFIX)/bin/t3-sandbox
	install -d $(DESTDIR)$(PREFIX)/share/t3-sandbox
	cp -r host sandbox $(DESTDIR)$(PREFIX)/share/t3-sandbox/

check:
	shellcheck bin/t3-sandbox host/*.sh sandbox/*.sh test/*.sh

test-host:
	bash test/host-setup.sh $(DISTRO)
