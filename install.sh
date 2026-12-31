#!/usr/bin/env bash
# auto-ai installer — fetch the latest (or pinned) GitHub Release binary.
# Usage:
#   curl -fsSL https://keepdevops.github.io/auto-ai/install.sh | bash
#   curl -fsSL https://keepdevops.github.io/auto-ai/install.sh | bash -s -- --dry-run
#   ./install.sh --version 1.0.0
#   ./install.sh --uninstall
#
# Environment:
#   AUTO_AI_REPO   GitHub owner/name for releases (default: keepdevops/auto-ai)
#   AUTO_AI_HOME   Install root (default: ~/.auto-ai)
#   BIN_DIR        Symlink directory (default: ~/.local/bin)
#
# NOTE: Entry-point names below are provisional and will be reconciled with
# the private source repo's docs/RELEASING.md artifact layout.

set -euo pipefail

INSTALLER_VERSION="0.1.0"

# ── Configurable entry points (reconcile with RELEASING.md) ───────────────────
# Space-separated basenames expected inside the release tarball; each is
# symlinked into BIN_DIR after install.
ENTRY_POINTS="auto-ai"

# ── Defaults ──────────────────────────────────────────────────────────────────
AUTO_AI_REPO="${AUTO_AI_REPO:-keepdevops/auto-ai}"
AUTO_AI_HOME="${AUTO_AI_HOME:-${HOME}/.auto-ai}"
BIN_DIR="${BIN_DIR:-${HOME}/.local/bin}"
GITHUB_API="${GITHUB_API:-https://api.github.com}"
GITHUB_HOST="${GITHUB_HOST:-https://github.com}"

DRY_RUN=0
DO_UNINSTALL=0
PINNED_VERSION=""
PRINT_INSTALLER_VERSION=0

# ── Helpers ───────────────────────────────────────────────────────────────────
info()  { printf '→ %s\n' "$*"; }
ok()    { printf '✓ %s\n' "$*"; }
warn()  { printf '! %s\n' "$*" >&2; }
die()   { printf '✗ %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
auto-ai installer

Usage:
  install.sh [--dry-run] [--version <tag>]
  install.sh --uninstall
  install.sh --version          # print this installer version
  install.sh -h | --help

Options:
  --dry-run           Show what would be installed; do not download or write files
  --version <tag>     Install a specific release tag (e.g. 1.0.0 or v1.0.0)
  --version           With no argument: print the installer script version
  --uninstall         Remove ~/.auto-ai and entry-point symlinks from BIN_DIR
  -h, --help          Show this help

Environment:
  AUTO_AI_REPO        GitHub repo for releases (default: keepdevops/auto-ai)
  AUTO_AI_HOME        Install root (default: ~/.auto-ai)
  BIN_DIR             Symlink directory (default: ~/.local/bin)
EOF
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

# ── Argument parsing ──────────────────────────────────────────────────────────
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --uninstall)
      DO_UNINSTALL=1
      shift
      ;;
    --version)
      if [ "$#" -ge 2 ] && [ "${2#-}" = "$2" ] && [ -n "${2:-}" ]; then
        PINNED_VERSION="$2"
        shift 2
      else
        PRINT_INSTALLER_VERSION=1
        shift
      fi
      ;;
    --version=*)
      PINNED_VERSION="${1#--version=}"
      if [ -z "$PINNED_VERSION" ]; then
        PRINT_INSTALLER_VERSION=1
      fi
      shift
      ;;
    *)
      die "Unknown option: $1 (try --help)"
      ;;
  esac
done

if [ "$PRINT_INSTALLER_VERSION" -eq 1 ]; then
  printf 'auto-ai-installer %s\n' "$INSTALLER_VERSION"
  exit 0
fi

# ── Uninstall ─────────────────────────────────────────────────────────────────
uninstall() {
  info "Uninstalling auto-ai"
  # shellcheck disable=SC2086
  for name in $ENTRY_POINTS; do
    link="${BIN_DIR}/${name}"
    if [ -L "$link" ] || [ -e "$link" ]; then
      if [ "$DRY_RUN" -eq 1 ]; then
        info "[dry-run] would remove ${link}"
      else
        rm -f "$link"
        ok "Removed ${link}"
      fi
    fi
  done
  if [ -d "$AUTO_AI_HOME" ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
      info "[dry-run] would remove ${AUTO_AI_HOME}"
    else
      rm -rf "$AUTO_AI_HOME"
      ok "Removed ${AUTO_AI_HOME}"
    fi
  else
    info "No install directory at ${AUTO_AI_HOME}"
  fi
  ok "Uninstall complete"
}

if [ "$DO_UNINSTALL" -eq 1 ]; then
  uninstall
  exit 0
fi

# ── Platform detection ────────────────────────────────────────────────────────
detect_platform() {
  local os arch
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  arch="$(uname -m)"

  case "$os" in
    darwin) os="macos" ;;
    linux)  os="linux" ;;
    *)      die "Unsupported OS: $(uname -s). Supported: macOS (arm64), Linux (x86_64)." ;;
  esac

  case "$arch" in
    arm64|aarch64) arch="arm64" ;;
    x86_64|amd64)  arch="x86_64" ;;
    *)             die "Unsupported architecture: $(uname -m)" ;;
  esac

  # Preference order: macos-arm64 first, then linux-x86_64 when available.
  case "${os}-${arch}" in
    macos-arm64|linux-x86_64)
      PLATFORM="${os}-${arch}"
      ;;
    macos-x86_64)
      die "macOS x86_64 is not supported yet. Use Apple Silicon (arm64), or set AUTO_AI_REPO to a fork that publishes that asset."
      ;;
    linux-arm64)
      die "Linux arm64 is not supported yet. Supported release assets: macos-arm64, linux-x86_64 (when published)."
      ;;
    *)
      die "Unsupported platform: ${os}-${arch}"
      ;;
  esac
}

# ── Release resolution ────────────────────────────────────────────────────────
# Prints: VERSION\tTAG (tag may include a leading v; VERSION is without it)
resolve_release() {
  need_cmd curl
  need_cmd sed
  need_cmd tr

  local api_url json tag version
  if [ -n "$PINNED_VERSION" ]; then
    tag="$PINNED_VERSION"
    case "$tag" in
      v*) version="${tag#v}" ;;
      *)  version="$tag"; tag="v${tag}" ;;
    esac
    # Prefer the literal tag the user passed if it already had v; try both.
    api_url="${GITHUB_API}/repos/${AUTO_AI_REPO}/releases/tags/${PINNED_VERSION}"
    if ! json="$(curl -fsSL "$api_url" 2>/dev/null)"; then
      api_url="${GITHUB_API}/repos/${AUTO_AI_REPO}/releases/tags/${tag}"
      if ! json="$(curl -fsSL "$api_url" 2>/dev/null)"; then
        api_url="${GITHUB_API}/repos/${AUTO_AI_REPO}/releases/tags/${version}"
        json="$(curl -fsSL "$api_url" 2>/dev/null)" || \
          die "No GitHub Release found for ${PINNED_VERSION} in ${AUTO_AI_REPO}."
      fi
    fi
    tag="$(printf '%s' "$json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)"
    [ -n "$tag" ] || die "Could not parse tag_name for release ${PINNED_VERSION}."
    case "$tag" in
      v*) version="${tag#v}" ;;
      *)  version="$tag" ;;
    esac
  else
    api_url="${GITHUB_API}/repos/${AUTO_AI_REPO}/releases/latest"
    if ! json="$(curl -fsSL "$api_url" 2>/dev/null)"; then
      die "No GitHub Release found for ${AUTO_AI_REPO} yet.
Publish a release with asset auto-ai-<version>-${PLATFORM}.tar.gz and SHA256SUMS,
then re-run this installer.
(Repo: ${GITHUB_HOST}/${AUTO_AI_REPO}/releases)"
    fi
    tag="$(printf '%s' "$json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)"
    [ -n "$tag" ] || die "Could not parse latest release tag from ${AUTO_AI_REPO}."
    case "$tag" in
      v*) version="${tag#v}" ;;
      *)  version="$tag" ;;
    esac
  fi

  printf '%s\t%s\n' "$version" "$tag"
}

asset_url() {
  local version="$1"
  local name="$2"
  printf '%s/%s/releases/download/v%s/%s\n' "$GITHUB_HOST" "$AUTO_AI_REPO" "$version" "$name"
}

# Some releases may tag without the leading v — try both download bases.
download_url_candidates() {
  local version="$1" tag="$2" name="$3"
  printf '%s/%s/releases/download/%s/%s\n' "$GITHUB_HOST" "$AUTO_AI_REPO" "$tag" "$name"
  if [ "$tag" != "v${version}" ]; then
    printf '%s/%s/releases/download/v%s/%s\n' "$GITHUB_HOST" "$AUTO_AI_REPO" "$version" "$name"
  fi
  if [ "$tag" != "$version" ]; then
    printf '%s/%s/releases/download/%s/%s\n' "$GITHUB_HOST" "$AUTO_AI_REPO" "$version" "$name"
  fi
}

fetch_to() {
  local dest="$1"
  shift
  local url ok_fetch=0
  for url in "$@"; do
    if curl -fsSL "$url" -o "$dest"; then
      ok_fetch=1
      break
    fi
  done
  [ "$ok_fetch" -eq 1 ] || return 1
}

verify_sha256() {
  local sums_file="$1"
  local archive_name="$2"
  local archive_path="$3"
  local expected actual

  need_cmd awk
  expected="$(awk -v f="$archive_name" '
    $2 == f || $2 == ("*" f) || $2 == ("./" f) { print $1; exit }
  ' "$sums_file")"
  [ -n "$expected" ] || die "No SHA256 entry for ${archive_name} in SHA256SUMS."

  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "$archive_path" | awk '{print $1}')"
  elif command -v shasum >/dev/null 2>&1; then
    actual="$(shasum -a 256 "$archive_path" | awk '{print $1}')"
  else
    die "Need sha256sum or shasum to verify the download."
  fi

  if [ "$actual" != "$expected" ]; then
    die "Checksum mismatch for ${archive_name}.
  expected: ${expected}
  actual:   ${actual}"
  fi
  ok "Checksum verified (${archive_name})"
}

# ── Install ───────────────────────────────────────────────────────────────────
main() {
  detect_platform
  need_cmd curl
  need_cmd tar
  need_cmd mktemp

  info "auto-ai installer ${INSTALLER_VERSION}"
  info "Platform: ${PLATFORM}"
  info "Release repo: ${AUTO_AI_REPO}"

  local version tag archive_name sums_name dest_dir tmp
  local resolved
  resolved="$(resolve_release)"
  version="$(printf '%s' "$resolved" | awk -F'\t' '{print $1}')"
  tag="$(printf '%s' "$resolved" | awk -F'\t' '{print $2}')"

  archive_name="auto-ai-${version}-${PLATFORM}.tar.gz"
  sums_name="SHA256SUMS"
  dest_dir="${AUTO_AI_HOME}/${version}"

  info "Release: ${tag} (version ${version})"
  info "Asset: ${archive_name}"

  if [ "$DRY_RUN" -eq 1 ]; then
    info "[dry-run] would download ${archive_name} and ${sums_name}"
    info "[dry-run] would verify SHA256"
    info "[dry-run] would unpack to ${dest_dir}"
    # shellcheck disable=SC2086
    for name in $ENTRY_POINTS; do
      info "[dry-run] would symlink ${BIN_DIR}/${name} → ${dest_dir}/${name}"
    done
    ok "Dry-run complete (nothing installed)"
    return 0
  fi

  tmp="$(mktemp -d "${TMPDIR:-/tmp}/auto-ai-install.XXXXXX")"
  # shellcheck disable=SC2064
  trap 'rm -rf "$tmp"' EXIT

  local archive_path sums_path
  archive_path="${tmp}/${archive_name}"
  sums_path="${tmp}/${sums_name}"

  info "Downloading ${sums_name}"
  # shellcheck disable=SC2046
  fetch_to "$sums_path" $(download_url_candidates "$version" "$tag" "$sums_name") || \
    die "Could not download ${sums_name} for ${tag} from ${AUTO_AI_REPO}.
Is the release published with a SHA256SUMS asset?"

  info "Downloading ${archive_name}"
  # shellcheck disable=SC2046
  fetch_to "$archive_path" $(download_url_candidates "$version" "$tag" "$archive_name") || \
    die "Could not download ${archive_name} for ${tag} from ${AUTO_AI_REPO}.
Expected asset name: auto-ai-<version>-${PLATFORM}.tar.gz
Supported platforms: macos-arm64 (primary), linux-x86_64 (when published)."

  verify_sha256 "$sums_path" "$archive_name" "$archive_path"

  info "Unpacking to ${dest_dir}"
  mkdir -p "$dest_dir"
  # Strip a single top-level directory if the tarball has one; otherwise extract as-is.
  if tar -tzf "$archive_path" | head -n1 | grep -q '/'; then
    tar -xzf "$archive_path" -C "$dest_dir" --strip-components=1 2>/dev/null || \
      tar -xzf "$archive_path" -C "$dest_dir"
  else
    tar -xzf "$archive_path" -C "$dest_dir"
  fi

  mkdir -p "$BIN_DIR"
  # shellcheck disable=SC2086
  for name in $ENTRY_POINTS; do
    local target="${dest_dir}/${name}"
    if [ ! -e "$target" ]; then
      # Common layout: bin/<name> inside the tarball
      if [ -e "${dest_dir}/bin/${name}" ]; then
        target="${dest_dir}/bin/${name}"
      else
        die "Entry point '${name}' not found in the archive (looked in ${dest_dir}/ and ${dest_dir}/bin/).
Update ENTRY_POINTS at the top of install.sh to match docs/RELEASING.md."
      fi
    fi
    chmod +x "$target" 2>/dev/null || true
    ln -sfn "$target" "${BIN_DIR}/${name}"
    ok "Linked ${BIN_DIR}/${name} → ${target}"
  done

  # Record current version for convenience
  printf '%s\n' "$version" > "${AUTO_AI_HOME}/current"
  ln -sfn "$dest_dir" "${AUTO_AI_HOME}/current-dir"

  printf '\n'
  ok "auto-ai ${version} installed"
  printf '\n'
  printf 'Next steps:\n'
  printf "  1. Ensure %s is on your PATH (e.g. export PATH=\"%s:\$PATH\")\n" "$BIN_DIR" "$BIN_DIR"
  printf '  2. Run:  auto-ai --help\n'
  printf '  3. Docs: https://keepdevops.github.io/auto-ai/\n'
  printf '\n'
  printf 'Uninstall:  curl -fsSL https://keepdevops.github.io/auto-ai/install.sh | bash -s -- --uninstall\n'
}

main
