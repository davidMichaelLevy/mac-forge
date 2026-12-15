# shellcheck shell=bash
# homebrew — install Homebrew if needed and export it for later modules.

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

# Homebrew's installer calls execute_sudo(), which runs commands directly when
# euid is already 0. It also aborts in check_run_command_as_root. When this
# bootstrap was started with sudo, skip that one guard so the existing
# escalation is forwarded instead of dropped and re-prompted.
install_official_homebrew() {
  local installer prefix group

  installer="$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

  if running_via_sudo; then
    installer="$(
      awk '
        /^check_run_command_as_root\(\)/ { print; print "  return 0"; next }
        { print }
      ' <<<"$installer"
    )"
    _run_with_child_logs bash env NONINTERACTIVE=1 /bin/bash -c "$installer"
    prefix=""
    if [ -x /opt/homebrew/bin/brew ]; then
      prefix="$(/opt/homebrew/bin/brew --prefix)"
    elif [ -x /usr/local/bin/brew ]; then
      prefix="$(/usr/local/bin/brew --prefix)"
    fi
    if [ -n "$prefix" ] && [ -d "$prefix" ]; then
      group="$(id -gn "$SUDO_USER" 2>/dev/null || echo staff)"
      run chown -R "${SUDO_USER}:${group}" "$prefix"
    fi
  else
    _run_with_child_logs bash /bin/bash -c "$installer"
  fi
}

if command_exists brew; then
  log_success "Homebrew already installed ($(brew --prefix))"
  log_info "Updating Homebrew"
  run_brew update
else
  log_info "Installing Homebrew (you may be prompted for your password)."
  if is_dry_run; then
    log_dim "[dry-run] Homebrew install script"
  else
    install_official_homebrew
  fi
  eval_brew_shellenv
  if ! is_dry_run && ! command_exists brew; then
    die "Homebrew installed but brew is not on PATH. Open a new terminal and re-run."
  fi
  log_success "Homebrew installed"
fi

if command_exists brew || is_dry_run; then
  export HOMEBREW_NO_ANALYTICS=1
  export HOMEBREW_NO_ENV_HINTS=1
fi

homebrew_autoupdate_status() {
  run_user_capture env PATH="$PATH" brew autoupdate status 2>/dev/null || true
}

homebrew_autoupdate_matches() {
  local status="$1"
  local greedy="$2"
  local interval="$3"

  printf '%s' "$status" | grep -q "installed and running" || return 1
  printf '%s' "$status" | grep -qF "$interval" || return 1
  printf '%s' "$status" | grep -q "Upgrade: formulae and casks" || return 1
  printf '%s' "$status" | grep -q "Cleanup: yes" || return 1
  printf '%s' "$status" | grep -q "AC power only: yes" || return 1
  if is_truthy "$greedy"; then
    printf '%s' "$status" | grep -q "Greedy cask upgrades: yes" || return 1
  else
    printf '%s' "$status" | grep -q "Greedy cask upgrades: yes" && return 1
  fi
  return 0
}

# The LaunchAgent has no terminal, so macOS checks App Management against
# Homebrew's ruby when a cask upgrade replaces an app. The brew_autoupdate
# script cannot be added: the App Management picker only accepts apps.
homebrew_autoupdate_app_management() {
  local pane ruby_dir ruby_link ruby_real state
  pane="x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles"
  ruby_dir="${HOMEBREW_REPOSITORY:-$(brew --repository)}/Library/Homebrew/vendor/portable-ruby/current/bin"
  ruby_link="$ruby_dir/ruby"

  if [ ! -d "${HOMEBREW_PREFIX:-$(brew --prefix)}/Caskroom" ]; then
    return 0
  fi
  if [ ! -x "$ruby_link" ]; then
    log_dim "App Management check skipped (Homebrew portable ruby not found)"
    return 0
  fi
  ruby_real="$(cd -P "$ruby_dir" && pwd)/ruby"

  state="$(tcc_state kTCCServiceSystemPolicyAppBundles "$ruby_real" "$ruby_link")"
  case "$state" in
    granted)
      log_success "App Management already allowed for Homebrew's ruby"
      ;;
    unknown)
      log_reminder "Allow ruby in Privacy & Security → App Management (approve the prompt when it appears), or scheduled cask upgrades cannot replace apps."
      ;;
    *)
      run_user open "$pane"
      log_task "Allow ruby in Privacy & Security → App Management, then re-run. If it is not listed, approve the prompt the next scheduled upgrade shows."
      log_dim "$ruby_real"
      ;;
  esac
}

apply_homebrew_autoupdate() {
  local want interval greedy status
  want="${HOMEBREW_AUTOUPDATE:-}"
  interval="${HOMEBREW_AUTOUPDATE_INTERVAL:-22:00}"
  greedy="${HOMEBREW_AUTOUPDATE_GREEDY:-false}"

  if [ -z "$want" ]; then
    log_info "Homebrew autoupdate: leave current"
    return 0
  fi

  if ! is_truthy "$want" && ! is_falsy "$want"; then
    log_warn "HOMEBREW_AUTOUPDATE=$want (use true, false, or empty)"
    return 0
  fi

  if is_dry_run; then
    if is_truthy "$want"; then
      log_dim "[dry-run] brew tap domt4/autoupdate && brew autoupdate start $interval --upgrade --cleanup --ac-only"
      log_dim "[dry-run] check App Management for Homebrew's ruby"
    else
      log_dim "[dry-run] brew autoupdate stop"
    fi
    return 0
  fi

  if ! command_exists brew; then
    return 0
  fi

  if is_falsy "$want"; then
    if homebrew_autoupdate_status | grep -q "installed and running"; then
      run_brew autoupdate stop
      log_success "Homebrew autoupdate stopped"
    else
      log_info "Homebrew autoupdate already off"
    fi
    return 0
  fi

  log_info "Homebrew autoupdate: $interval"
  run_brew tap domt4/autoupdate
  if ! run_user env PATH="$PATH" brew trust --command domt4/autoupdate/autoupdate >/dev/null 2>&1; then
    log_dim "brew trust skipped (already trusted or older Homebrew)"
  fi

  status="$(homebrew_autoupdate_status)"
  if homebrew_autoupdate_matches "$status" "$greedy" "$interval"; then
    log_success "Homebrew autoupdate already scheduled"
  else
    run_user env PATH="$PATH" brew autoupdate delete >/dev/null 2>&1 || true
    if is_truthy "$greedy"; then
      run_brew autoupdate start "$interval" --upgrade --cleanup --ac-only --greedy
    else
      run_brew autoupdate start "$interval" --upgrade --cleanup --ac-only
    fi
    log_success "Homebrew autoupdate scheduled ($interval)"
  fi

  homebrew_autoupdate_app_management
}

# Scheduled check that only notifies (libexec/brew-update-check). Upgrades
# happen when you choose, in TopOff or a terminal, so sudo can ask for a
# password and App Management is checked against that app, not a background job.
BREW_UPDATE_CHECK_LABEL="mac-forge.brew-update-check"

brew_update_check_plist() {
  local script="$1" hour="$2" minute="$3" greedy="$4" log="$5"
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$BREW_UPDATE_CHECK_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$script</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>BREW_UPDATE_CHECK_GREEDY</key>
    <string>$greedy</string>
  </dict>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key>
    <integer>$hour</integer>
    <key>Minute</key>
    <integer>$minute</integer>
  </dict>
  <key>ProcessType</key>
  <string>Background</string>
  <key>LowPriorityIO</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$log</string>
  <key>StandardErrorPath</key>
  <string>$log</string>
</dict>
</plist>
EOF
}

apply_brew_update_check() {
  local want time hour minute greedy user uid home dir script agents plist log tmp changed=0
  want="${HOMEBREW_UPDATE_CHECK:-}"
  time="${HOMEBREW_UPDATE_CHECK_TIME:-22:00}"
  greedy=false
  is_truthy "${HOMEBREW_UPDATE_CHECK_GREEDY:-false}" && greedy=true

  user="$(macos_bootstrap_login_user)"
  uid="$(id -u "$user")"
  home="$(eval printf '%s' "~$user")"
  dir="$home/Library/Application Support/mac-forge"
  script="$dir/brew-update-check"
  agents="$home/Library/LaunchAgents"
  plist="$agents/$BREW_UPDATE_CHECK_LABEL.plist"
  log="$home/Library/Logs/mac-forge/brew-update-check.out"

  if [ -z "$want" ]; then
    log_info "Homebrew update check: leave current"
    return 0
  fi
  if ! is_truthy "$want" && ! is_falsy "$want"; then
    log_warn "HOMEBREW_UPDATE_CHECK=$want (use true, false, or empty)"
    return 0
  fi

  if is_falsy "$want"; then
    if is_dry_run; then
      log_dim "[dry-run] remove $plist"
      return 0
    fi
    if [ -f "$plist" ]; then
      run_user launchctl bootout "gui/$uid/$BREW_UPDATE_CHECK_LABEL" >/dev/null 2>&1 || true
      run_user rm -f "$plist" "$script"
      log_success "Homebrew update check removed"
    else
      log_info "Homebrew update check already off"
    fi
    return 0
  fi

  if ! [[ "$time" =~ ^([01]?[0-9]|2[0-3]):([0-5][0-9])$ ]]; then
    log_warn "HOMEBREW_UPDATE_CHECK_TIME=$time (use 24-hour HH:MM)"
    return 0
  fi
  hour=$((10#${BASH_REMATCH[1]}))
  minute=$((10#${BASH_REMATCH[2]}))

  if is_dry_run; then
    log_dim "[dry-run] install $script and $plist (daily at $time)"
    return 0
  fi

  run_user mkdir -p "$dir" "$agents" "$(dirname "$log")"
  if ! cmp -s "$MACOS_BOOTSTRAP_ROOT/libexec/brew-update-check" "$script"; then
    run_user cp "$MACOS_BOOTSTRAP_ROOT/libexec/brew-update-check" "$script"
    run_user chmod 755 "$script"
    changed=1
  fi

  tmp="$(mktemp "${TMPDIR:-/tmp}/mac-forge-plist.XXXXXX")"
  brew_update_check_plist "$script" "$hour" "$minute" "$greedy" "$log" >"$tmp"
  if ! cmp -s "$tmp" "$plist"; then
    chmod 644 "$tmp"
    run_user cp "$tmp" "$plist"
    changed=1
  fi
  rm -f "$tmp"

  if [ "$changed" -eq 0 ] && launchctl print "gui/$uid/$BREW_UPDATE_CHECK_LABEL" >/dev/null 2>&1; then
    log_success "Homebrew update check already scheduled ($time)"
  else
    run_user launchctl bootout "gui/$uid/$BREW_UPDATE_CHECK_LABEL" >/dev/null 2>&1 || true
    run_user launchctl bootstrap "gui/$uid" "$plist"
    log_success "Homebrew update check scheduled daily at $time"
    # Shown when the job is first installed or changed, not on every run.
    log_reminder "Allow terminal-notifier in System Settings → Notifications, style Alerts, so update notices stay until clicked."
    log_reminder "Allow TopOff in Privacy & Security → App Management so its upgrades replace apps in place."
  fi
  check_update_notifications "$uid"
}

# Notification permission can only be granted by the user (or MDM), so forge
# checks it: post a test notice, and if macOS refuses (terminal-notifier exits
# 3), reset the permission so the next notice asks for it again.
check_update_notifications() {
  local uid="$1" notifier group="mac-forge.notify-test" rc=0
  notifier="$(command -v terminal-notifier || true)"
  [ -n "$notifier" ] || notifier="$(brew --prefix 2>/dev/null)/bin/terminal-notifier"
  if [ ! -x "$notifier" ]; then
    log_warn "terminal-notifier not installed; run the packages module"
    return 0
  fi
  run_user "$notifier" -title "mac-forge" -message "Homebrew update notices are on." \
    -group "$group" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then
    log_success "Update notifications allowed"
    return 0
  fi
  log_warn "terminal-notifier cannot post notifications (exit $rc)"
  run_user tccutil reset UserNotification fr.julienxx.oss.terminal-notifier >/dev/null 2>&1 || true
  run_user "$notifier" -title "mac-forge" -message "Click Allow so Homebrew update notices can appear." \
    -group "$group" >/dev/null 2>&1 || true
  log_reminder "Click Allow on the terminal-notifier prompt, or turn it on in System Settings → Notifications → terminal-notifier (style Alerts). Then re-run: ./bootstrap.sh homebrew"
}

apply_homebrew_autoupdate
apply_brew_update_check
