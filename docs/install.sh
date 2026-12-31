#!/usr/bin/env bash
# auto-ai installer — fetch a GitHub Release binary per docs/RELEASING.md.
# Usage:
#   curl -fsSL https://keepdevops.github.io/auto-ai/install.sh | bash
#   curl -fsSL https://keepdevops.github.io/auto-ai/install.sh | bash -s -- --dry-run
#   AUTO_AI_VERSION=1.0.0 ./install.sh
#   ./install.sh --version 1.0.0
#   ./install.sh --uninstall
#
# Environment:
#   AUTO_AI_REPO     GitHub owner/name for releases (default: keepdevops/auto-ai)
#   AUTO_AI_VERSION  Pin a release version (same as --version <tag>)
#   AUTO_AI_HOME     Install root (default: ~/.auto-ai)
#   BIN_DIR          Symlink directory (default: ~/.local/bin)

set -euo pipefail

INSTALLER_VERSION="0.2.0"

# ── Entry points (docs/RELEASING.md §4) ───────────────────────────────────────
ENTRY_POINTS="auto-ai auto-ai-rag auto-ai-web"

# ── Defaults ──────────────────────────────────────────────────────────────────
AUTO_AI_REPO="${AUTO_AI_REPO:-keepdevops/auto-ai}"
AUTO_AI_HOME="${AUTO_AI_HOME:-${HOME}/.auto-ai}"
BIN_DIR="${BIN_DIR:-${HOME}/.local/bin}"
GITHUB_API="${GITHUB_API:-https://api.github.com}"
GITHUB_HOST="${GITHUB_HOST:-https://github.com}"
DEFAULT_MODELS_DIR="/Users/Shared/llama/models"

DRY_RUN=0
DO_UNINSTALL=0
PINNED_VERSION="${AUTO_AI_VERSION:-}"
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
  --uninstall         Remove entry-point symlinks and ~/.auto-ai
  -h, --help          Show this help

Environment:
  AUTO_AI_REPO        GitHub repo for releases (default: keepdevops/auto-ai)
  AUTO_AI_VERSION     Pin a release version (same as --version <tag>)
  AUTO_AI_HOME        Install root (default: ~/.auto-ai)
  BIN_DIR             Symlink directory (default: ~/.local/bin)
EOF
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

is_on_path() {
  case ":${PATH}:" in
    *:"$1":*) return 0 ;;
    *)        return 1 ;;
  esac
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
  if [ -e "$AUTO_AI_HOME" ] || [ -L "$AUTO_AI_HOME" ]; then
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

  case "${os}-${arch}" in
    macos-arm64|linux-x86_64)
      PLATFORM="${os}-${arch}"
      ;;
    macos-x86_64)
      die "macOS x86_64 is not supported. Use Apple Silicon (arm64)."
      ;;
    linux-arm64)
      die "Linux arm64 is not supported. Supported: macos-arm64, linux-x86_64."
      ;;
    *)
      die "Unsupported platform: ${os}-${arch}"
      ;;
  esac
}

# ── Release resolution ────────────────────────────────────────────────────────
# Prints: VERSION\tTAG  (tag includes leading v; VERSION does not)
resolve_release() {
  need_cmd curl
  need_cmd sed

  local api_url json tag version
  if [ -n "$PINNED_VERSION" ]; then
    case "$PINNED_VERSION" in
      v*) tag="$PINNED_VERSION"; version="${PINNED_VERSION#v}" ;;
      *)  version="$PINNED_VERSION"; tag="v${PINNED_VERSION}" ;;
    esac
    api_url="${GITHUB_API}/repos/${AUTO_AI_REPO}/releases/tags/${tag}"
    if ! json="$(curl -fsSL "$api_url" 2>/dev/null)"; then
      api_url="${GITHUB_API}/repos/${AUTO_AI_REPO}/releases/tags/${PINNED_VERSION}"
      json="$(curl -fsSL "$api_url" 2>/dev/null)" || \
        die "No GitHub Release found for ${PINNED_VERSION} in ${AUTO_AI_REPO}.
Expected tag v${version} with assets auto-ai-${version}-*.tar.gz and SHA256SUMS.
(Repo: ${GITHUB_HOST}/${AUTO_AI_REPO}/releases)"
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
Publish a release tagged v<version> with assets:
  auto-ai-<version>-macos-arm64.tar.gz
  auto-ai-<version>-linux-x86_64.tar.gz
  SHA256SUMS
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
  local url
  for url in "$@"; do
    if curl -fsSL "$url" -o "$dest"; then
      return 0
    fi
  done
  return 1
}

file_sha256() {
  local path="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$path" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    # macOS has no sha256sum; fall back to shasum -a 256
    shasum -a 256 "$path" | awk '{print $1}'
  else
    die "Need sha256sum or shasum to verify the download."
  fi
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

  actual="$(file_sha256 "$archive_path")"
  if [ "$actual" != "$expected" ]; then
    die "Checksum mismatch for ${archive_name}.
  expected: ${expected}
  actual:   ${actual}"
  fi
  ok "Checksum verified (${archive_name})"
}

# Extract archive into dest_dir so it directly contains bin/, build/, …
# If the tarball has a single nested top dir, strip it (--strip-components=1).
unpack_archive() {
  local archive_path="$1"
  local dest_dir="$2"
  local stage top_count top_name strip

  stage="$(mktemp -d "${TMPDIR:-/tmp}/auto-ai-unpack.XXXXXX")"
  tar -xzf "$archive_path" -C "$stage"

  top_count=0
  top_name=""
  for entry in "$stage"/*; do
    [ -e "$entry" ] || continue
    top_count=$((top_count + 1))
    top_name="$(basename "$entry")"
  done

  # Strip only when a single nested package root contains the expected layout
  # (bin/ or build/auto-ai). A flat archive whose only top entry is bin/ must
  # not be stripped.
  strip=0
  if [ "$top_count" -eq 1 ] && [ -d "${stage}/${top_name}" ]; then
    if [ -d "${stage}/${top_name}/bin" ] || [ -e "${stage}/${top_name}/build/auto-ai" ]; then
      strip=1
    fi
  fi
  rm -rf "$stage"

  mkdir -p "$dest_dir"
  if [ "$strip" -eq 1 ]; then
    tar -xzf "$archive_path" -C "$dest_dir" --strip-components=1
  else
    tar -xzf "$archive_path" -C "$dest_dir"
  fi
}

backup_if_customized_config() {
  # If dest already has config/default.yaml, back it up before we replace the tree.
  local dest_dir="$1"
  local cfg="${dest_dir}/config/default.yaml"
  local stamp backup

  if [ -f "$cfg" ]; then
    stamp="$(date +%Y%m%d%H%M%S)"
    backup="${cfg}.bak.${stamp}"
    if [ "$DRY_RUN" -eq 1 ]; then
      info "[dry-run] would back up existing ${cfg} → ${backup}"
    else
      cp -p "$cfg" "$backup"
      ok "Backed up existing config/default.yaml → ${backup}"
    fi
  fi
}

preserve_custom_config_from_previous() {
  # After unpack, if previous current had a customized default.yaml and the new
  # tree has a stock one, keep the user's copy (with a .stock backup of the new).
  local dest_dir="$1"
  local prev_cfg="${AUTO_AI_HOME}/current/config/default.yaml"
  local new_cfg="${dest_dir}/config/default.yaml"

  if [ ! -f "$prev_cfg" ] || [ ! -f "$new_cfg" ]; then
    return 0
  fi
  # Skip if previous current is the same dest (reinstall)
  if [ "$(readlink "${AUTO_AI_HOME}/current" 2>/dev/null || true)" = "$dest_dir" ]; then
    return 0
  fi
  if cmp -s "$prev_cfg" "$new_cfg" 2>/dev/null; then
    return 0
  fi
  # Previous differs from new stock — treat previous as customized and preserve it.
  if [ "$DRY_RUN" -eq 1 ]; then
    info "[dry-run] would preserve customized config/default.yaml from previous current"
    return 0
  fi
  cp -p "$new_cfg" "${new_cfg}.stock"
  cp -p "$prev_cfg" "$new_cfg"
  ok "Preserved customized config/default.yaml (stock saved as default.yaml.stock)"
}

link_entry_points() {
  local name target
  mkdir -p "$BIN_DIR"
  # shellcheck disable=SC2086
  for name in $ENTRY_POINTS; do
    target="${AUTO_AI_HOME}/current/bin/${name}"
    if [ ! -e "$target" ]; then
      die "Entry point missing after install: ${target}"
    fi
    ln -sfn "$target" "${BIN_DIR}/${name}"
    ok "Linked ${BIN_DIR}/${name} → ${target}"
  done
}

post_install() {
  local prefix="${AUTO_AI_HOME}/current"
  local wheel
  local os_name

  need_cmd python3

  info "Creating Python venv at ${prefix}/.venv"
  python3 -m venv "${prefix}/.venv"
  info "Upgrading pip"
  "${prefix}/.venv/bin/pip" install --upgrade pip
  # shellcheck disable=SC2086
  wheel="$(echo "${prefix}"/wheels/auto_ai-*.whl)"
  if [ ! -f "$wheel" ]; then
    die "No wheel found at ${prefix}/wheels/auto_ai-*.whl"
  fi
  info "Installing ${wheel}"
  "${prefix}/.venv/bin/pip" install "$wheel"

  info "Installing Playwright Chromium"
  if ! "${prefix}/.venv/bin/playwright" install chromium; then
    warn "playwright install chromium failed — you may need to re-run it manually."
  fi
  os_name="$(uname -s | tr '[:upper:]' '[:lower:]')"
  if [ "$os_name" = "linux" ]; then
    warn "On Linux you may also need system libraries:"
    warn "  ${prefix}/.venv/bin/playwright install-deps chromium"
  fi

  if [ ! -f "${prefix}/.env" ]; then
    if [ -f "${prefix}/config/env.example" ]; then
      cp "${prefix}/config/env.example" "${prefix}/.env"
      ok "Created ${prefix}/.env from config/env.example"
    else
      warn "No config/env.example found; skipped .env creation"
    fi
  else
    info "Keeping existing ${prefix}/.env"
  fi

  warn "Models are not shipped. Set AUTOAI_MODELS_DIR to your GGUF/MLX models directory."
  warn "  export AUTOAI_MODELS_DIR=${DEFAULT_MODELS_DIR}"
  warn "  (default documented path; change if your models live elsewhere)"
}

print_next_steps() {
  printf '\n'
  ok "auto-ai installed"
  printf '\n'
  printf 'Next steps:\n'
  if ! is_on_path "$BIN_DIR"; then
    printf "  0. Ensure %s is on your PATH:\n" "$BIN_DIR"
    printf "       export PATH=\"%s:\$PATH\"\n" "$BIN_DIR"
  fi
  printf '  1. export AUTOAI_MODELS_DIR=/path/to/models\n'
  printf '     (default documented path: %s)\n' "$DEFAULT_MODELS_DIR"
  printf '  2. auto-ai --help\n'
  printf '  3. auto-ai-rag          # Python pipeline\n'
  printf '  4. auto-ai-web          # Web UI → http://localhost:3000\n'
  printf '\n'
  printf 'Docs: https://keepdevops.github.io/auto-ai/\n'
  printf 'Uninstall:\n'
  printf '  curl -fsSL https://keepdevops.github.io/auto-ai/install.sh | bash -s -- --uninstall\n'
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
  if [ -n "$PINNED_VERSION" ]; then
    info "Pinned version: ${PINNED_VERSION}"
  fi

  local version tag archive_name sums_name dest_dir tmp resolved
  local archive_path sums_path fresh latest_bak name required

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
    info "[dry-run] would verify SHA256 (sha256sum or shasum -a 256)"
    info "[dry-run] would unpack to ${dest_dir}/ (bin/ build/ lib/ config/ web/ wheels/ …)"
    info "[dry-run] would back up customized config/default.yaml if present"
    info "[dry-run] would symlink ${AUTO_AI_HOME}/current → ${dest_dir}"
    # shellcheck disable=SC2086
    for name in $ENTRY_POINTS; do
      info "[dry-run] would symlink ${BIN_DIR}/${name} → ${AUTO_AI_HOME}/current/bin/${name}"
    done
    info "[dry-run] would create venv, pip install wheels/auto_ai-*.whl"
    info "[dry-run] would run playwright install chromium"
    info "[dry-run] would copy config/env.example → .env if missing"
    info "[dry-run] would print AUTOAI_MODELS_DIR hint (models not shipped)"
    ok "Dry-run complete (nothing installed)"
    return 0
  fi

  tmp="$(mktemp -d "${TMPDIR:-/tmp}/auto-ai-install.XXXXXX")"
  # shellcheck disable=SC2064
  trap 'rm -rf "${tmp:-}"' EXIT

  archive_path="${tmp}/${archive_name}"
  sums_path="${tmp}/${sums_name}"

  info "Downloading ${sums_name}"
  # shellcheck disable=SC2046
  fetch_to "$sums_path" $(download_url_candidates "$version" "$tag" "$sums_name") || \
    die "Could not download ${sums_name} for ${tag} from ${AUTO_AI_REPO}."

  info "Downloading ${archive_name}"
  # shellcheck disable=SC2046
  fetch_to "$archive_path" $(download_url_candidates "$version" "$tag" "$archive_name") || \
    die "Could not download ${archive_name} for ${tag} from ${AUTO_AI_REPO}.
Expected asset: auto-ai-<version>-${PLATFORM}.tar.gz on tag ${tag}."

  verify_sha256 "$sums_path" "$archive_name" "$archive_path"

  # Back up existing config in dest before replacing (same-version reinstall)
  if [ -d "$dest_dir" ]; then
    backup_if_customized_config "$dest_dir"
    # Stage into a fresh tree then swap, to avoid partial mixes
    fresh="$(mktemp -d "${TMPDIR:-/tmp}/auto-ai-fresh.XXXXXX")"
    unpack_archive "$archive_path" "$fresh"
    # Restore backed-up customized config into the new tree
    latest_bak=""
    if [ -d "${dest_dir}/config" ]; then
      latest_bak="$(find "${dest_dir}/config" -maxdepth 1 -name 'default.yaml.bak.*' -type f 2>/dev/null | sort -r | head -n1 || true)"
    fi
    if [ -n "$latest_bak" ] && [ -f "${fresh}/config/default.yaml" ]; then
      if ! cmp -s "$latest_bak" "${fresh}/config/default.yaml" 2>/dev/null; then
        cp -p "${fresh}/config/default.yaml" "${fresh}/config/default.yaml.stock"
        cp -p "$latest_bak" "${fresh}/config/default.yaml"
        ok "Restored customized config/default.yaml into new install (stock saved)"
      fi
    fi
    rm -rf "$dest_dir"
    mkdir -p "$AUTO_AI_HOME"
    mv "$fresh" "$dest_dir"
  else
    mkdir -p "$AUTO_AI_HOME"
    unpack_archive "$archive_path" "$dest_dir"
    preserve_custom_config_from_previous "$dest_dir"
  fi

  # Validate expected layout
  for required in \
      bin/auto-ai bin/auto-ai-rag bin/auto-ai-web \
      build/auto-ai config web wheels LICENSE NOTICE
  do
    if [ ! -e "${dest_dir}/${required}" ]; then
      die "Archive layout missing ${required} under ${dest_dir}.
Expected bin/, build/, lib/, config/, web/, wheels/, LICENSE, NOTICE."
    fi
  done

  # Flip current only after successful unpack + layout check
  ln -sfn "$dest_dir" "${AUTO_AI_HOME}/current"
  ok "Pointed ${AUTO_AI_HOME}/current → ${dest_dir}"

  link_entry_points
  post_install
  print_next_steps
}

main
