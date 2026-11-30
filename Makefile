# Also the tailnet device name, so sandboxes on different hosts don't collide.
# Short host name: an FQDN's dots aren't valid in Incus or Tailscale names.
NAME ?= $(shell uname -n | cut -d. -f1)-sandbox
IMAGE ?= images:ubuntu/26.04
SNAP ?= manual

.PHONY: help up host-setup create connect login pair shell status doctor update snapshot snapshots restore destroy uninstall check

help:
	@printf '%s\n' \
	  'make up          Everything below, in order, from a fresh host' \
	  'make host-setup  Install and initialise Incus on this host (sudo)' \
	  'make create      Create or re-provision the sandbox' \
	  'make connect     Log the sandbox into Tailscale and GitHub; start T3' \
	  'make login       Sign in Claude, Codex and OpenCode in the sandbox' \
	  'make pair        Print a one-time code to link the sandbox in T3' \
	  'make shell       Open a shell in the sandbox as the agent user' \
	  'make status      Show the sandbox state' \
	  'make doctor      Check the sandbox, T3 and every sign-in, with fixes' \
	  'make update      Update now instead of nightly, then run doctor' \
	  'make snapshot    Snapshot the sandbox (SNAP=name)' \
	  'make snapshots   List snapshots' \
	  'make restore     Roll the sandbox back to a snapshot (SNAP=name)' \
	  'make destroy     Delete the sandbox and its snapshots (asks first)' \
	  'make uninstall   Destroy the sandbox, then remove Incus from this host (sudo)' \
	  'make check       Lint the scripts'

# Runs the rest with the incus-admin group that host-setup just added, so it
# works without logging out and back in. (Arch ships no `sg`.) Plain `make`,
# not $(MAKE), so `make -n up` doesn't run it; variables are passed explicitly
# because sudo drops the environment.
up: host-setup
	sudo -u "$$USER" -g incus-admin make NAME=$(NAME) IMAGE=$(IMAGE) create connect login pair

host-setup:
	sudo bash host/setup.sh "$$USER"

create:
	bash host/create.sh $(NAME) $(IMAGE)

connect:
	bash host/connect.sh $(NAME)

login:
	bash host/login.sh $(NAME)

pair:
	incus exec $(NAME) -- su - agent -c 't3 pair --tailscale --ttl 15m'

shell:
	incus exec $(NAME) -- su - agent

status:
	incus list $(NAME)

doctor:
	bash host/doctor.sh $(NAME)

update:
	bash host/update.sh $(NAME)

snapshot:
	incus snapshot create $(NAME) $(SNAP)

snapshots:
	incus snapshot list $(NAME)

restore:
	incus snapshot restore $(NAME) $(SNAP)

destroy:
	bash host/destroy.sh $(NAME)

uninstall: destroy
	sudo bash host/uninstall.sh

check:
	shellcheck host/*.sh sandbox/*.sh
