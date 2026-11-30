#!/usr/bin/env bash
# Create the GitHub Release for TAG with the files in DIR. Safe to re-run:
# skips a release already published, and replaces a draft, which is what an
# interrupted `gh release create` leaves (it publishes only after uploading).
set -euo pipefail

tag=${1:?usage: github-release.sh TAG DIR}
dir=${2:?}
repo=${GITHUB_REPOSITORY:?}

# One listing, which fails loudly: guessing on an API error could let an
# older tag through below.
releases=$(gh release list --repo "$repo" --limit 100 --json tagName,isDraft,isLatest)
state=$(jq -r --arg t "$tag" '.[] | select(.tagName == $t) | if .isDraft then "draft" else "published" end' <<<"$releases")
[[ $state != published ]] || exit 0
[[ $state != draft ]] || gh release delete "$tag" --repo "$repo" --yes

# Publishing an older tag would make it Latest, rolling every repo back.
latest=$(jq -r '.[] | select(.isLatest) | .tagName' <<<"$releases")
if [[ -n $latest && $(printf '%s\n' "$latest" "$tag" | sort -V | tail -1) != "$tag" ]]; then
  echo "$latest is newer than $tag" >&2
  exit 1
fi
gh release create "$tag" --repo "$repo" --verify-tag --latest --title "$tag" --generate-notes "$dir"/*
