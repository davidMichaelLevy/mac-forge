# shellcheck shell=bash
# docker — Docker Desktop settings (when the docker-desktop cask is installed).
#   DOCKER_DESKTOP_AUTO_UPDATES: false stops Docker Desktop's own updater, which
#     replaces Docker.app behind Homebrew's back; a failed update leaves the app
#     deleted. Homebrew (brew upgrade --cask docker-desktop) updates it instead.
#   DOCKER_DESKTOP_DEFAULT_SOCKET: true creates /var/run/docker.sock, which
#     tools that ignore Docker contexts (Testcontainers, Docker SDKs, IDEs) use.
# Empty leaves a setting as it is.

if [ -z "${MACOS_BOOTSTRAP_ROOT:-}" ]; then
  MACOS_BOOTSTRAP_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  # shellcheck source=../lib/common.sh
  source "$MACOS_BOOTSTRAP_ROOT/lib/common.sh"
  macos_bootstrap_load_config
fi

if ! module_is_enabled "${BASH_SOURCE[0]}"; then
  return 0 2>/dev/null || exit 0
fi

eval_brew_shellenv

if ! is_dry_run && ! run_user env PATH="$PATH" brew list --cask docker-desktop >/dev/null 2>&1; then
  log_info "Docker Desktop is not installed — nothing to configure."
  return 0 2>/dev/null || exit 0
fi

docker_home="$(eval printf '%s' "~$(macos_bootstrap_login_user)")"
docker_settings="$docker_home/Library/Group Containers/group.com.docker/settings-store.json"

# The key's current value as true/false, or nothing if unset.
docker_setting() {
  plutil -extract "$1" raw -o - "$docker_settings" 2>/dev/null || true
}

# Set a boolean key from a config value (true/false; empty = leave it).
# Prints the key if it changed.
apply_docker_setting() {
  local key="$1" want="$2" label="$3"
  [ -n "$want" ] || return 0
  if is_truthy "$want"; then want=true; else want=false; fi

  if is_dry_run; then
    log_dim "[dry-run] set $key=$want in $docker_settings"
    return 0
  fi
  if [ "$(docker_setting "$key")" = "$want" ]; then
    log_success "$label already $want"
    return 0
  fi
  run_user plutil -replace "$key" -bool "$want" "$docker_settings"
  log_success "$label set to $want"
  printf '%s\n' "$key" >>"$docker_changed"
}

docker_desktop_running() {
  pgrep -xq "Docker Desktop" || pgrep -xq Docker
}

if ! is_dry_run; then
  if docker_desktop_running; then
    log_warn "Docker Desktop is running and rewrites its settings on quit."
    log_task "Quit Docker Desktop, then re-run ./bootstrap.sh docker to apply its settings."
    return 0 2>/dev/null || exit 0
  fi
  if [ ! -f "$docker_settings" ]; then
    run_user mkdir -p "$(dirname "$docker_settings")"
    run_user sh -c 'printf "{}\n" > "$1"' sh "$docker_settings"
  fi
fi

docker_changed="$(mktemp "${TMPDIR:-/tmp}/mac-forge-docker.XXXXXX")"

log_info "Applying Docker Desktop settings"
apply_docker_setting AutoDownloadUpdates "${DOCKER_DESKTOP_AUTO_UPDATES:-}" "Automatic updates"
apply_docker_setting EnableDefaultDockerSocket "${DOCKER_DESKTOP_DEFAULT_SOCKET:-}" "Default Docker socket (/var/run/docker.sock)"

if grep -qx EnableDefaultDockerSocket "$docker_changed" && is_truthy "${DOCKER_DESKTOP_DEFAULT_SOCKET:-}"; then
  log_task "Open Docker Desktop and approve the admin prompt so it can create /var/run/docker.sock."
fi
rm -f "$docker_changed"

log_success "Docker Desktop configured"
