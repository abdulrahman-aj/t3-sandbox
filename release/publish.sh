#!/usr/bin/env bash
# Sign the packages from `make packages` and lay out where they're served:
#   SITE     GitHub Pages: the apt repo (deb/), dnf repo (rpm/), key.asc and
#            the Windows installer (install.ps1, windows/)
#   RELEASE  GitHub Release assets: the pacman repo, plus the .deb and .rpm
# Each release replaces the previous repos, so they offer only the newest
# version; older ones stay downloadable from their GitHub Releases.
# Signs with the one secret key in $GNUPGHOME.
set -euo pipefail

packages=$(realpath "${1:?usage: publish.sh PACKAGES SITE RELEASE}")
site=${2:?}
release=${3:?}
mkdir -p "$site/deb" "$site/rpm" "$release"
site=$(realpath "$site")
release=$(realpath "$release")
fpr=$(gpg --list-secret-keys --with-colons | awk -F: '$1 == "fpr" { print $10; exit }')
[[ -n $fpr ]] || { echo "no secret key in GNUPGHOME" >&2; exit 1; }
sign() { gpg --batch --yes --local-user "$fpr" "$@"; }

gpg --armor --export "$fpr" >"$site/key.asc"

# apt: a flat repo, so the source line is `deb [signed-by=...] URL/deb ./`.
cp "$packages"/*.deb "$site/deb/"
(
  cd "$site/deb"
  apt-ftparchive packages . >Packages
  apt-ftparchive -o APT::FTPArchive::Release::Origin=t3-sandbox release . >Release
  sign --clearsign --output InRelease Release
)

# dnf: signed packages and signed metadata (gpgcheck and repo_gpgcheck).
cp "$packages"/*.rpm "$site/rpm/"
rpmsign --define "_openpgp_sign_id $fpr" --define "_gpg_name $fpr" --addsign "$site"/rpm/*.rpm
createrepo_c --quiet "$site/rpm"
sign --armor --detach-sign "$site/rpm/repodata/repomd.xml"
url=https://abdulrahman-aj.github.io/t3-sandbox
cat >"$site/rpm/t3-sandbox.repo" <<REPO
[t3-sandbox]
name=t3-sandbox
baseurl=$url/rpm
gpgcheck=1
repo_gpgcheck=1
gpgkey=$url/key.asc
REPO

# pacman: a repo served from the latest GitHub Release, so its Server is
# .../releases/latest/download. Release assets can't be symlinks, so the
# database goes up under the name pacman fetches.
cp "$packages"/*.pkg.tar.zst "$release/"
(
  cd "$release"
  for pkg in *.pkg.tar.zst; do sign --detach-sign "$pkg"; done
  repo-add --quiet t3-sandbox.db.tar.gz ./*.pkg.tar.zst
  rm t3-sandbox.db t3-sandbox.files
  mv t3-sandbox.db.tar.gz t3-sandbox.db
  mv t3-sandbox.files.tar.gz t3-sandbox.files
  sign --detach-sign t3-sandbox.db
)
cp "$packages"/*.deb "$site"/rpm/*.rpm "$release/"

# Windows: install.ps1 at the site root for `irm .../install.ps1 | iex`, and
# the files it fetches in windows/, so they come from the same release.
mkdir -p "$site/windows"
cp "$(dirname "$0")"/../windows/* "$site/windows/"
cp "$site/windows/install.ps1" "$site/install.ps1"
