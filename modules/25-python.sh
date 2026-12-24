# shellcheck shell=bash
# python — install prebuilt CPython with uv. One version is the default `python`; extras are optional.

if [ -z "${MACOS_BOOTSTRAP_ROOT:-}" ]; then
  MACOS_BOOTSTRAP_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  # shellcheck source=../lib/common.sh
  source "$MACOS_BOOTSTRAP_ROOT/lib/common.sh"
  macos_bootstrap_load_config
fi

if ! module_is_enabled "${BASH_SOURCE[0]}"; then
  return 0 2>/dev/null || exit 0
fi

want="${PYTHON_DEFAULT_VERSION:-}"
extras="${PYTHON_EXTRA_VERSIONS:-}"
if [ -z "$want" ] && [ -z "$extras" ]; then
  log_info "No PYTHON_DEFAULT_VERSION or PYTHON_EXTRA_VERSIONS — not installing Python."
  return 0 2>/dev/null || exit 0
fi

eval_local_bin

if ! command_exists uv && ! is_dry_run; then
  die "uv is not on PATH. Run the packages module first."
fi

# install_cpython VERSION [uv flags...]
install_cpython() {
  local version="$1"
  shift

  case "$version" in
    latest) version=3 ;;
  esac
  # --upgrade fetches the newest matching release instead of settling for one
  # already installed. uv rejects it for exact versions.
  case "$version" in
    *.*.*) ;;
    *) set -- --upgrade "$@" ;;
  esac

  # shellcheck disable=SC2046
  run_user uv python install $(uv_verbosity_flags) "$@" "$version"
}

if [ -n "$want" ]; then
  log_info "Default Python: $want (from PYTHON_DEFAULT_VERSION)"
  # --default also links python and python3 into ~/.local/bin.
  install_cpython "$want" --default --preview-features python-install-default
fi

if [ -n "$extras" ]; then
  log_info "Extra CPythons (installed, not the default): $extras"
  for spec in $extras; do
    install_cpython "$spec" || log_warn "Could not install extra CPython '${spec}' — skipping"
  done
fi

if ! is_dry_run && [ -n "$want" ]; then
  python_bin="$(uv python dir --bin)/python"
  "$python_bin" -c 'import ssl' || die "$python_bin cannot import ssl"
  log_success "$("$python_bin" --version 2>&1) ($python_bin)"
fi
