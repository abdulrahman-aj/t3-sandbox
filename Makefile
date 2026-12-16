# For working on this repo. Users run the t3-sandbox command (bin/).
PREFIX ?= $(HOME)/.local
USER_UNITS = $(PREFIX)/lib/systemd/user
DISTRO ?= images:debian/13
VERSION := $(shell sed -n 's/^version=//p' bin/t3-sandbox)

.PHONY: help install check packages test-host test-repos

help:
	@printf '%s\n' \
	  'make install     Install t3-sandbox into PREFIX (default ~/.local; DESTDIR too)' \
	  'make check       Lint the scripts and run the quick tests' \
	  'make packages    Build the .deb, .rpm and Arch package into out/packages' \
	  'make test-host   Test host setup in a throwaway VM (DISTRO=images:debian/13)' \
	  'make test-repos  Install this version from the published repos on each distro'

# Copies, so the installed command doesn't change under a running sandbox
# when this checkout does.
install:
	install -Dm755 bin/t3-sandbox $(DESTDIR)$(PREFIX)/bin/t3-sandbox
	install -d $(DESTDIR)$(PREFIX)/share/t3-sandbox
	cp -r host sandbox $(DESTDIR)$(PREFIX)/share/t3-sandbox/
	ln -sfn ../share/t3-sandbox/sandbox/heavy/heavy $(DESTDIR)$(PREFIX)/bin/heavy
	install -d $(DESTDIR)$(PREFIX)/lib/systemd/user-environment-generators
	ln -sfn ../../../share/t3-sandbox/host/heavy-policy.sh \
	  $(DESTDIR)$(PREFIX)/lib/systemd/user-environment-generators/70-t3-sandbox-heavy
	install -Dm644 completions/t3-sandbox.bash $(DESTDIR)$(PREFIX)/share/bash-completion/completions/t3-sandbox
	install -Dm644 completions/t3-sandbox.fish $(DESTDIR)$(PREFIX)/share/fish/vendor_completions.d/t3-sandbox.fish
	install -Dm644 completions/_t3-sandbox $(DESTDIR)$(PREFIX)/share/zsh/site-functions/_t3-sandbox
	install -Dm644 -t $(DESTDIR)$(PREFIX)/share/icons/hicolor/scalable/apps package/icons/*.svg
	install -d "$(DESTDIR)$(USER_UNITS)"
	sed 's| /usr/share/t3-sandbox/host/link.sh| "$(PREFIX)/share/t3-sandbox/host/link.sh"|' \
	  package/t3-sandbox-link.service > "$(DESTDIR)$(USER_UNITS)/t3-sandbox-link.service"
	install -m644 package/t3-sandbox-link.timer "$(DESTDIR)$(USER_UNITS)/"
	@if [ -z "$(DESTDIR)" ] && systemctl --user show-environment >/dev/null 2>&1; then \
	  systemctl --user link "$(abspath $(USER_UNITS))/t3-sandbox-link.service" && \
	  systemctl --user daemon-reload && \
	  systemctl --user enable --now "$(abspath $(USER_UNITS))/t3-sandbox-link.timer"; \
	fi

check:
	shellcheck bin/t3-sandbox completions/t3-sandbox.bash host/*.sh package/*.sh sandbox/*.sh sandbox/heavy/remote.sh test/*.sh test/fake-ssh release/*.sh windows/*.sh
# tray.py is parsed, not compiled, so no __pycache__ lands in the packages.
	python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' host/tray.py
	bash test/tailnet-policy.sh
	bash test/https-connects.sh
	bash test/sandbox-isolated.sh sandbox/isolated.sh
	bash test/agent-config.sh
	bash test/t3-settings.sh
	bash test/serve-t3.sh
	bash test/link.sh
	bash test/install-link.sh
	bash test/obsolete-settings.sh
	bash test/up-limits.sh
	bash test/heavy-policy.sh
	python3 test/test-heavy.py
	bash test/apt-mirror.sh

packages:
	rm -rf out/packages && mkdir -p out/packages
	for p in deb rpm archlinux; do VERSION=$(VERSION) nfpm package -p $$p -t out/packages/ || exit 1; done

test-host: packages
	bash test/host-setup.sh $(DISTRO)

test-repos:
	for d in images:debian/13 images:ubuntu/26.04 images:fedora/45 images:archlinux; do bash test/repo-install.sh $$d $(VERSION) || exit 1; done
