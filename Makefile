# Also the tailnet device name, so sandboxes on different hosts don't collide.
# Short host name: an FQDN's dots aren't valid in Incus or Tailscale names.
NAME ?= $(shell uname -n | cut -d. -f1)-sandbox
IMAGE ?= images:ubuntu/26.04
SNAP ?=

# Until you log out and back in, your shell lacks the incus-admin group that
# setup.sh adds, so the first `make up` runs as you with that group. (Arch
# ships no `sg`.) Later runs need no sudo.
AS_INCUS = $(if $(filter incus-admin,$(shell id -nG)),,sudo -u "$$USER" -g incus-admin)
PAIR = incus exec $(NAME) -- su - agent -c 't3 pair --tailscale --ttl 15m'

.PHONY: help up pair shell doctor update snapshot restore destroy uninstall check

help:
	@printf '%s\n' \
	  'make up          Set up the host and sandbox, or re-run to repair the sandbox' \
	  'make doctor      Check the sandbox, T3, updates and sign-ins, with fixes' \
	  'make shell       Open a shell in the sandbox as the agent user' \
	  'make pair        Print a one-time code to link the sandbox in T3' \
	  'make update      Update now instead of nightly, then run doctor' \
	  'make snapshot    Snapshot the sandbox (SNAP=name, optional)' \
	  'make restore     List snapshots, or roll back to one (SNAP=name)' \
	  'make destroy     Delete the sandbox and its snapshots (asks first)' \
	  'make uninstall   Destroy the sandbox, then remove Incus from this host (sudo)' \
	  'make check       Lint the scripts'

# Host setup only while Incus isn't usable yet, so a repair needs no sudo.
up:
	incus storage show default >/dev/null 2>&1 || sudo bash host/setup.sh "$$USER"
	$(AS_INCUS) bash host/create.sh $(NAME) $(IMAGE)
	$(AS_INCUS) bash host/connect.sh $(NAME)
	$(AS_INCUS) bash host/login.sh $(NAME)
	$(AS_INCUS) $(PAIR)

pair:
	$(PAIR)

shell:
	incus exec $(NAME) -- su - agent

doctor:
	bash host/doctor.sh $(NAME)

update:
	bash host/update.sh $(NAME)

snapshot:
	incus snapshot create $(NAME) $(SNAP)

restore:
	$(if $(SNAP),incus snapshot restore $(NAME) $(SNAP),incus snapshot list $(NAME))

destroy:
	bash host/destroy.sh $(NAME)

uninstall: destroy
	sudo bash host/uninstall.sh

check:
	shellcheck host/*.sh sandbox/*.sh
