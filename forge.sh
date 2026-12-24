#!/usr/bin/env bash
# macos-bootstrap — apply modules to this Mac.
#
#   ./forge.sh                  # run every module
#   ./forge.sh packages git     # run selected modules
#
set -euo pipefail

MACOS_BOOTSTRAP_ROOT="$(cd "$(dirname "$0")" && pwd)"
export MACOS_BOOTSTRAP_ROOT

# shellcheck source=lib/common.sh
source "$MACOS_BOOTSTRAP_ROOT/lib/common.sh"

SKIP_OS_CHECK=false
LIST_ONLY=false
RUN_DOCTOR=false

usage() {
  cat <<'EOF'
mac-forge — apply configuration modules to this Mac

Usage:
  ./forge.sh [options] [modules...]

Options:
  -h, --help         Show this help
  -y, --yes          Don't ask for confirmation
  --dry-run          Print commands without running them
  -q, -qq, --quiet   Quieter child tools (-qq/--quiet hides their output)
  -v, -vv, --verbose Louder child tools (--verbose is -vv)
  --list             List available modules and exit
  --skip-os-check    Allow running off macOS (for dry-run / CI)
  doctor             Report what's already installed and configured

Verbosity stacks like pip. No flag is today's output. Extra -q/-v cap.

Modules (all of them, in order, if you omit the list):
  prereqs     Xcode Command Line Tools, Rosetta
  homebrew    Install Homebrew; daily update check that notifies (LaunchAgent)
  packages    Brewfile formulae, casks, and exclusive sets (Docker or OrbStack)
  docker      Docker Desktop settings (auto-updates, /var/run/docker.sock)
  chrome      Google Chrome sign-in and sync for your Google account
  firefox     Firefox Account sign-in and Sync
  python      Install CPython with uv (default plus optional extra versions)
  java        Install JDKs with SDKMAN (default plus extra versions)
  macos       Finder, Dock, keyboard, screenshots, and other defaults
  preinstalled Remove MACOS_REMOVE_APPS (uninstall, or Dock unpin if protected)
  shell       Make sure zsh is the login shell
  git         user.name, user.email, sane defaults, Meld as diff/merge tool
  ssh         ed25519 key plus macOS keychain agent
  dotfiles    Copy shell/editor config into $HOME; ~/.zshrc sources the store

Edit config/config.sh and config/Brewfile before the first real run.
Defaults come from config.defaults.sh; config.sh overrides them.

Examples:
  ./forge.sh
  ./forge.sh --dry-run
  ./forge.sh -y packages git
  ./forge.sh -q macos
  ./forge.sh --verbose packages
  ./forge.sh doctor
EOF
}

for arg in "$@"; do
  case "$arg" in
    -h|--help)
      usage
      exit 0
      ;;
  esac
done

macos_bootstrap_adopt_sudo_identity

VERBOSITY=0
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    -y|--yes)
      ASSUME_YES=true
      shift
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --quiet|--verbose|-q*)
      if macos_bootstrap_apply_verbosity_arg "$1"; then
        shift
      else
        die "Unknown option: $1 (see --help)"
      fi
      ;;
    -v*)
      if macos_bootstrap_apply_verbosity_arg "$1"; then
        shift
      else
        die "Unknown option: $1 (see --help)"
      fi
      ;;
    --list)
      LIST_ONLY=true
      shift
      ;;
    --skip-os-check)
      SKIP_OS_CHECK=true
      shift
      ;;
    doctor|--doctor)
      RUN_DOCTOR=true
      shift
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "Unknown option: $1 (see --help)"
      ;;
    *)
      break
      ;;
  esac
done

export DRY_RUN ASSUME_YES VERBOSITY

print_banner() {
  printf '%s\n' "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  printf '%s\n' "  macos-bootstrap"
  printf '%s\n' "  New Mac → known configuration"
  printf '%s\n' "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  if is_dry_run; then
    log_warn "Dry run — no changes will be made."
  fi
}

print_module_list() {
  local path name
  printf 'Available modules:\n'
  for path in $(list_module_files); do
    name="$(module_name_from_path "$path")"
    printf '  %-12s %s\n' "$name" "$(basename "$path")"
  done
}

resolve_module_path() {
  local want="$1"
  local path name
  for path in $(list_module_files); do
    name="$(module_name_from_path "$path")"
    if [ "$name" = "$want" ] || [ "$(basename "$path" .sh)" = "$want" ]; then
      printf '%s' "$path"
      return 0
    fi
  done
  return 1
}

doctor_preinstalled() {
  local name app path pinned label leftover

  printf '\n    Preinstalled apps\n'
  if is_falsy "${MODULE_PREINSTALLED_ENABLED:-}"; then
    log_dim "module off (MODULE_PREINSTALLED_ENABLED=false)"
  fi
  if [ "${#MACOS_REMOVE_APPS[@]}" -eq 0 ]; then
    log_dim "MACOS_REMOVE_APPS is empty"
    return 0
  fi

  # shellcheck source=lib/preinstalled.sh
  source "$MACOS_BOOTSTRAP_ROOT/lib/preinstalled.sh"

  if ! pinned="$(preinstalled_dock_labels)"; then
    log_warn "Dock         could not read Dock preferences"
    pinned=""
  fi

  for name in "${MACOS_REMOVE_APPS[@]}"; do
    if ! app="$(preinstalled_find_app "$name")"; then
      log_success "$(printf '%-17s not installed' "$name")"
    elif preinstalled_is_protected "$app"; then
      log_success "$(printf '%-17s protected by macOS' "$name")"
    else
      log_warn "$(printf '%-17s still installed (run ./forge.sh preinstalled)' "$name")"
    fi
    while IFS= read -r label; do
      if [ -n "$label" ] && preinstalled_names_equal "$label" "$name"; then
        log_warn "$(printf '%-17s pinned in the Dock' "$name")"
        break
      fi
    done <<<"$pinned"
    case "${name#Apple }" in
      GarageBand)
        if [ ! -d /Applications/GarageBand.app ] && ! preinstalled_logic_installed; then
          leftover=""
          while IFS= read -r path; do
            [ -e "$path" ] && leftover="$path"
          done < <(preinstalled_garageband_paths)
          if [ -n "$leftover" ]; then
            log_warn "$(printf '%-17s sound libraries remain (%s)' "$name" "$leftover")"
          fi
        fi
        ;;
      Photos)
        if ! preinstalled_photos_hotplug_disabled; then
          log_warn "$(printf '%-17s opens when a device connects' "$name")"
        fi
        ;;
    esac
  done
}

# Names from `brew bundle check --verbose` lines such as
# "→ Formula git needs to be installed or updated." Extra args go to brew.
brewfile_unsatisfied() {
  brew bundle check --verbose "$@" 2>&1 \
    | sed -nE 's/^→ [^ ]+ (.+) needs to be .*/\1/p' \
    | sort -u
}

# Warn about packages that are not installed; list available updates separately.
doctor_brewfile() {
  local file="$1"
  local missing="" updates="" name

  if brew bundle check --no-upgrade --file="$file" >/dev/null 2>&1; then
    log_success "Brewfile     all listed packages installed"
  else
    missing="$(brewfile_unsatisfied --no-upgrade --file="$file" || true)"
    if [ -z "$missing" ]; then
      log_warn "Brewfile     check failed (run brew bundle check --verbose --file=$file)"
      return 0
    fi
    log_warn "Brewfile     not installed (run ./bootstrap.sh packages):"
    while IFS= read -r name; do
      log_warn "  $name"
    done <<<"$missing"
  fi

  # Without --no-upgrade, brew reports missing and outdated packages alike.
  updates="$(brewfile_unsatisfied --file="$file" | grep -vxF -e "$missing" || true)"
  [ -n "$updates" ] || return 0
  log_info "Updates available (run ./bootstrap.sh packages to install):"
  while IFS= read -r name; do
    log_info "  $name"
  done <<<"$updates"
}

run_doctor() {
  local ok missing java_home java_id local_python

  log_step "Doctor"
  printf '    OS:          %s %s\n' "$(uname -s)" "$(uname -m)"
  if is_macos; then
    printf '    Product:     %s %s (%s)\n' \
      "$(sw_vers -productName)" "$(sw_vers -productVersion)" "$(sw_vers -buildVersion)"
  else
    log_warn "Not macOS — remaining checks are best-effort."
  fi

  printf '\n    Tooling\n'
  if is_macos && xcode-select -p >/dev/null 2>&1; then
    log_success "Xcode CLT   $(xcode-select -p)"
  else
    log_warn "Xcode CLT   not found"
  fi
  if is_macos; then
    if has_full_disk_access; then
      log_success "Full Disk  granted to $(terminal_app_name)"
    else
      log_warn "Full Disk  not granted to $(terminal_app_name)"
    fi
  fi

  eval_brew_shellenv
  eval_local_bin

  for cmd in brew git gh nvim starship fnm uv mise meld rg fd fzf bat eza; do
    if command_exists "$cmd"; then
      ok="$(command -v "$cmd")"
      log_success "$(printf '%-11s %s' "$cmd" "$ok")"
    else
      log_warn "$(printf '%-11s missing' "$cmd")"
    fi
  done

  printf '\n    Python\n'
  if command_exists uv; then
    local_python="$(uv python dir --bin)/python"
    if [ ! -x "$local_python" ]; then
      log_warn "$(printf '%-11s missing (run ./bootstrap.sh python)' "python")"
    elif "$local_python" -c 'import ssl' >/dev/null 2>&1; then
      log_success "$(printf '%-11s %s' "python" "$("$local_python" --version 2>&1) $local_python")"
    else
      log_warn "$(printf '%-11s %s cannot import ssl' "python" "$local_python")"
    fi
    while IFS= read -r ver; do
      [ -n "$ver" ] || continue
      log_success "$(printf '%-11s %s' "installed" "$ver")"
    done < <(uv python list --only-installed --managed-python 2>/dev/null | awk '{ print $1 }' | sort -u)
  else
    log_warn "uv           missing"
  fi

  printf '\n    Java\n'
  eval_sdkman
  if [ -s "${SDKMAN_DIR}/bin/sdkman-init.sh" ]; then
    log_success "$(printf '%-11s %s' "SDKMAN" "$SDKMAN_DIR")"
    if command_exists java; then
      log_success "$(printf '%-11s %s' "java" "$(java -version 2>&1 | awk 'NR==1 { print; exit }')")"
    else
      log_warn "$(printf '%-11s missing (run ./bootstrap.sh java)' "java")"
    fi
    for java_home in "$SDKMAN_DIR/candidates/java"/*; do
      [ -d "$java_home" ] || continue
      java_id="${java_home##*/}"
      [ "$java_id" = "current" ] && continue
      log_success "$(printf '%-11s %s' "installed" "$java_id")"
    done
  else
    log_warn "SDKMAN      missing"
  fi

  printf '\n    Identity\n'
  if command_exists git; then
    printf '    git user:    %s\n' "$(git config --global user.name 2>/dev/null || echo '(unset)')"
    printf '    git email:   %s\n' "$(git config --global user.email 2>/dev/null || echo '(unset)')"
  fi

  printf '\n    SSH\n'
  missing=1
  for key in "$HOME/.ssh/id_ed25519" "$HOME/.ssh/id_rsa"; do
    if [ -f "$key" ]; then
      log_success "key          $key"
      missing=0
    fi
  done
  if [ "$missing" -eq 1 ]; then
    log_warn "key          none found"
  fi
  if [ -f "$HOME/.ssh/config" ]; then
    log_success "config       $HOME/.ssh/config"
  else
    log_warn "config       missing"
  fi

  printf '\n    Dotfiles\n'
  for link in .zshrc .zprofile; do
    if [ -L "$HOME/$link" ]; then
      log_warn "$(printf '%-11s symlink (should source ~/.config/mac-forge/dotfiles)' "$link")"
    elif [ -f "$HOME/$link" ] && grep -qF "mac-forge/dotfiles/${link#.}" "$HOME/$link"; then
      log_success "$(printf '%-11s sources the mac-forge store' "$link")"
    elif [ -e "$HOME/$link" ]; then
      log_warn "$(printf '%-11s exists (does not source the store)' "$link")"
    else
      log_warn "$(printf '%-11s missing' "$link")"
    fi
  done
  for link in .gitignore_global .editorconfig; do
    if [ -L "$HOME/$link" ]; then
      log_success "$(printf '%-11s -> %s' "$link" "$(readlink "$HOME/$link")")"
    elif [ -e "$HOME/$link" ]; then
      log_warn "$(printf '%-11s exists (not a symlink)' "$link")"
    else
      log_warn "$(printf '%-11s missing' "$link")"
    fi
  done

  if is_macos; then
    doctor_preinstalled
  fi

  if is_macos && command_exists brew; then
    printf '\n    Brewfile\n'
    doctor_brewfile "$MACOS_BOOTSTRAP_ROOT/config/Brewfile"
  fi

  printf '\n'
}

# --- doctor / list can run before config ---------------------------------

if [ "$LIST_ONLY" = true ]; then
  print_module_list
  exit 0
fi

macos_bootstrap_load_config

if [ "$RUN_DOCTOR" = true ]; then
  print_banner
  run_doctor
  exit 0
fi

MODULE_QUEUE=""
if [ $# -gt 0 ]; then
  while [ $# -gt 0 ]; do
    resolved="$(resolve_module_path "$1" || true)"
    if [ -z "$resolved" ]; then
      die "Unknown module: $1 (try --list)"
    fi
    MODULE_QUEUE="$MODULE_QUEUE $resolved"
    shift
  done
else
  for path in $(list_module_files); do
    MODULE_QUEUE="$MODULE_QUEUE $path"
  done
fi

if [ "$SKIP_OS_CHECK" != true ]; then
  require_macos
fi

print_banner
log_info "Root: $MACOS_BOOTSTRAP_ROOT"
if is_truthy "${SET_MACHINE_NAMES:-true}"; then
  macos_bootstrap_resolve_machine_names
  if [ -n "${MACOS_RESOLVED_COMPUTER_NAME:-}" ]; then
    log_info "ComputerName: $MACOS_RESOLVED_COMPUTER_NAME"
  fi
  if [ -n "${HOST_NAME:-}" ]; then
    log_info "HostName: $MACOS_RESOLVED_HOST_NAME (override)"
  fi
  if [ -n "${LOCAL_HOST_NAME:-}" ]; then
    log_info "LocalHostName: $MACOS_RESOLVED_LOCAL_HOST_NAME (override)"
  fi
else
  log_info "Machine names: leave current"
fi
if [ -n "${USER_NAME:-}" ] || [ -n "${USER_EMAIL:-}" ]; then
  log_info "Identity: ${USER_NAME:-} <${USER_EMAIL:-}>"
fi

log_step "Plan"
for path in $MODULE_QUEUE; do
  log_info "$(module_name_from_path "$path")"
done

if ! confirm "Run these modules on this Mac?"; then
  log_warn "Aborted."
  exit 1
fi

if is_macos; then
  log_step "Full Disk Access"
  macos_bootstrap_check_full_disk_access
fi

FAILED=0
for path in $MODULE_QUEUE; do
  name="$(module_name_from_path "$path")"
  log_step "Module: $name"
  # shellcheck disable=SC1090
  if ! source "$path"; then
    log_error "Module $name failed"
    FAILED=1
  fi
done

macos_bootstrap_sudo_stop

log_step "Done"
if [ "$FAILED" -ne 0 ]; then
  log_user_tasks_summary
  die "One or more modules failed."
fi

if is_dry_run; then
  log_success "Dry run finished. Re-run without --dry-run to apply."
else
  log_success "Bootstrap finished."
  log_info "Open a new terminal so shell and PATH changes take effect."
  log_info "Some macOS defaults apply fully after logout or restart."
  if is_macos && [ "$USER_TASK_COUNT" -eq 0 ] && has_full_disk_access; then
    log_reminder "Nothing left that needs it: turn off Full Disk Access for $(terminal_app_name) in Privacy & Security."
  fi
fi
log_user_tasks_summary
