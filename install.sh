#!/bin/sh
# ZeroDay installer for Linux (x86_64 or aarch64). POSIX sh. Fails closed. No sudo.
#
# Customer command (latest release, or a named version such as 0.0.5):
#   curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/dwero-xyz/zeroday-releases/main/install.sh | sh
#   curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/dwero-xyz/zeroday-releases/main/install.sh | sh -s -- 0.0.5
#
# Steps:
#   1. download SHA256SUMS and SHA256SUMS.sig from the public releases repository;
#   2. verify the SSH signature over SHA256SUMS with the release key embedded below;
#   3. download the Linux tarball for this machine and check its checksum;
#   4. check the tarball's file list, then unpack into ./zeroday-<version>-linux-<arch>/.
#
# Writes only inside the current folder: the final zeroday-<version>-linux-<arch>/ folder and a
# temporary .zeroday-install.<pid>/ folder that is removed at the end. If anything fails, the
# final folder is removed again. The whole script is inside main(), which runs only when the
# last line is read, so a cut-off download runs nothing.
#
# Environment: ZD_RELEASE_REPO=owner/name selects another releases repository. The embedded
# key is still the only trust anchor: a repository signed with another key is refused.
#
# The key line below must equal tools/release/allowed_signers. test-install.sh checks that.

ZD_DEFAULT_REPO="dwero-xyz/zeroday-releases"
ZD_WEB="https://github.com"
ZD_PROTO="=https"
ZD_NAMESPACE="zeroday-release"
ZD_RELEASE_KEY='release-2026-01 namespaces="zeroday-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIL5p7eN2w45a/kQsDSayk39NQ33SlpCENZ1Nfx9dy+mx'

STAGE=""
FINAL=""
CREATED=""

die() {
  echo "install: FAIL: $*" >&2
  exit 1
}

info() {
  echo "install: $*"
}

usage() {
  cat <<'EOF'
usage: install.sh [VERSION]
  VERSION   for example 0.0.5 (or v0.0.5). Leave it out for the latest release.
Installs into ./zeroday-<version>-linux-<arch>/ in the current folder.
EOF
}

cleanup() {
  rc=$?
  if [ "$rc" -ne 0 ] && [ -n "$CREATED" ]; then
    rm -rf -- "$CREATED"
  fi
  if [ -n "$STAGE" ]; then
    rm -rf -- "$STAGE"
  fi
  exit "$rc"
}

# fetch URL DEST: HTTPS only (file:// is allowed only in the test copy, see test-install.sh).
fetch() {
  curl --proto "$ZD_PROTO" --tlsv1.2 -fsSL --retry 2 -o "$2" "$1" </dev/null \
    || die "download failed: $1"
}

main() {
  [ "$#" -le 1 ] || { usage >&2; die "give at most one argument: a version such as 0.0.5"; }
  REQ="${1:-latest}"
  case "$REQ" in
    -h | --help) usage; return 0 ;;
  esac

  command -v curl >/dev/null 2>&1 || die "curl is needed"
  command -v ssh-keygen >/dev/null 2>&1 || die "ssh-keygen is needed (OpenSSH 8.2 or newer)"
  command -v sha256sum >/dev/null 2>&1 || die "sha256sum is needed (GNU coreutils)"
  command -v tar >/dev/null 2>&1 || die "tar is needed"

  OS="$(uname -s)"
  [ "$OS" = Linux ] || die "this installer is for Linux only (found $OS)"
  case "$(uname -m)" in
    x86_64 | amd64) ARCH=x86_64 ;;
    aarch64 | arm64) ARCH=aarch64 ;;
    *) die "unsupported CPU: $(uname -m). Needs x86_64 or aarch64." ;;
  esac

  REPO="${ZD_RELEASE_REPO:-$ZD_DEFAULT_REPO}"
  case "$REPO" in
    */*) ;;
    *) die "ZD_RELEASE_REPO must be owner/name" ;;
  esac
  case "$REPO" in
    *[!A-Za-z0-9._/-]* | /* | */ | */*/* | *..*) die "ZD_RELEASE_REPO must be owner/name" ;;
  esac

  if [ "$REQ" = latest ]; then
    BASE="$ZD_WEB/$REPO/releases/latest/download"
  else
    V="${REQ#v}"
    printf '%s\n' "$V" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$' \
      || { usage >&2; die "not a version: $REQ (use for example 0.0.5, or leave it out)"; }
    BASE="$ZD_WEB/$REPO/releases/download/v$V"
  fi

  STAGE="./.zeroday-install.$$"
  mkdir "$STAGE" || die "cannot create $STAGE (is it already there?)"
  trap cleanup EXIT
  trap 'exit 1' INT TERM HUP

  # --- 1 and 2: the sums and their signature, checked with the embedded key ---
  fetch "$BASE/SHA256SUMS" "$STAGE/SHA256SUMS"
  fetch "$BASE/SHA256SUMS.sig" "$STAGE/SHA256SUMS.sig"
  printf '%s\n' "$ZD_RELEASE_KEY" > "$STAGE/allowed_signers"
  SIGNER="$(printf '%s\n' "$ZD_RELEASE_KEY" | awk '{ print $1 }')"
  ssh-keygen -Y verify -f "$STAGE/allowed_signers" -I "$SIGNER" -n "$ZD_NAMESPACE" \
    -s "$STAGE/SHA256SUMS.sig" < "$STAGE/SHA256SUMS" >/dev/null 2>&1 \
    || die "SIGNATURE DOES NOT VERIFY: SHA256SUMS was not signed by the ZeroDay release key. Do NOT use this download. Nothing was installed."
  info "OK   signature over SHA256SUMS (key $SIGNER)"

  # --- which tarball: the one for this CPU, named in the signed sums ---
  SUFFIX="-linux-$ARCH.tar.gz"
  if [ "$REQ" = latest ]; then
    CANDIDATES="$(awk -v s="$SUFFIX" '
      { f = $2; sub(/^\*/, "", f)
        if (index(f, "zeroday-") == 1 && length(f) > length(s) && substr(f, length(f) - length(s) + 1) == s) print f }
    ' "$STAGE/SHA256SUMS")"
    [ "$(printf '%s\n' "$CANDIDATES" | grep -c .)" -eq 1 ] \
      || die "SHA256SUMS does not list exactly one zeroday tarball for $ARCH"
    NAME="$CANDIDATES"
    VER="${NAME#zeroday-}"
    VER="${VER%"$SUFFIX"}"
    printf '%s\n' "$VER" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$' \
      || die "the tarball name in SHA256SUMS has an odd version: $NAME"
  else
    VER="$V"
    NAME="zeroday-$VER$SUFFIX"
  fi

  MATCHES="$(awk -v n="$NAME" '{ f = $2; sub(/^\*/, "", f); if (f == n) c++ } END { print c + 0 }' "$STAGE/SHA256SUMS")"
  [ "$MATCHES" -eq 1 ] || die "SHA256SUMS does not list $NAME (version $VER for $ARCH is not in this release)"

  FINAL="./zeroday-$VER-linux-$ARCH"
  [ ! -e "$FINAL" ] || die "$FINAL already exists. Move it away, or run the installer in another folder."

  # --- 3: the tarball, checked against its line in the signed sums ---
  fetch "$BASE/$NAME" "$STAGE/$NAME"
  awk -v n="$NAME" '{ f = $2; sub(/^\*/, "", f); if (f == n) print }' "$STAGE/SHA256SUMS" > "$STAGE/one.sums"
  (cd "$STAGE" && sha256sum -c one.sums >/dev/null) \
    || die "checksum mismatch for $NAME: the file was changed or damaged. Do NOT use it. Nothing was installed."
  info "OK   $NAME matches its checksum"

  # --- 4: the file list of the tarball, then unpack ---
  BASEDIR="zeroday-$VER-linux-$ARCH"
  tar -tvzf "$STAGE/$NAME" </dev/null > "$STAGE/listing" || die "cannot read $NAME"
  awk -v b="$BASEDIR" '
    { mode = substr($1, 1, 1); n = $NF
      if (mode != "-" && mode != "d") bad = 1
      if (n == b "/") next
      if (mode == "-" && (n == b "/zeroday" || n == b "/zeroday-cli" || n == b "/LICENSE" || n == b "/THIRD-PARTY-NOTICES")) { seen++; next }
      bad = 1
    }
    END { if (bad || seen != 4) exit 1 }
  ' "$STAGE/listing" || die "$NAME has unexpected contents. Nothing was installed."

  mkdir "$STAGE/unpack" || die "cannot create unpack folder"
  tar -xzf "$STAGE/$NAME" --no-same-owner -C "$STAGE/unpack" </dev/null || die "cannot unpack $NAME"

  mkdir "$FINAL" || die "cannot create $FINAL"
  CREATED="$FINAL"
  for f in zeroday zeroday-cli LICENSE THIRD-PARTY-NOTICES; do
    mv "$STAGE/unpack/$BASEDIR/$f" "$FINAL/$f" || die "cannot place $f"
  done
  chmod 755 "$FINAL/zeroday" "$FINAL/zeroday-cli"
  CREATED=""

  info "OK   installed ZeroDay $VER ($ARCH) into $FINAL"
  info "     files: zeroday, zeroday-cli, LICENSE, THIRD-PARTY-NOTICES"
}

main "$@"
