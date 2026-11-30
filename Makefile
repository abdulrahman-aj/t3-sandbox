NAME ?= t3-sandbox
IMAGE ?= images:ubuntu/26.04
SNAP ?= manual

.PHONY: help host-setup create connect shell status snapshot snapshots restore destroy check

help:
	@printf '%s\n' \
	  'make host-setup  Install and initialise Incus on this host (sudo, once)' \
	  'make create      Create or re-provision the sandbox' \
	  'make connect     Log the sandbox into Tailscale and GitHub; start T3' \
	  'make shell       Open a shell in the sandbox as the agent user' \
	  'make status      Show the sandbox state' \
	  'make snapshot    Snapshot the sandbox (SNAP=name)' \
	  'make snapshots   List snapshots' \
	  'make restore     Roll the sandbox back to a snapshot (SNAP=name)' \
	  'make destroy     Delete the sandbox and its snapshots' \
	  'make check       Lint the scripts'

host-setup:
	sudo bash host/setup.sh "$$USER"

create:
	bash host/create.sh $(NAME) $(IMAGE)

connect:
	bash host/connect.sh $(NAME)

shell:
	incus exec $(NAME) -- su - agent

status:
	incus list $(NAME)

snapshot:
	incus snapshot create $(NAME) $(SNAP)

snapshots:
	incus snapshot list $(NAME)

restore:
	incus snapshot restore $(NAME) $(SNAP)

destroy:
	incus delete --force --interactive $(NAME)

check:
	shellcheck host/*.sh sandbox/*.sh
