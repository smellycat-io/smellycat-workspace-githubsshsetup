#!/usr/bin/env bash
set -euo pipefail

# Usage:
#   bash ~/setup_github_ssh.sh [--ask] "you@example.com"

EMAIL=""
KEY=""          # set by select_key()
PUB=""          # set by select_key()
SSH_CONFIG="${HOME}/.ssh/config"
VERBOSE_LOG="/tmp/github_ssh_verbose_$$.log"
FORCE_ASK=false

bold() { printf "\033[1m%s\033[0m\n" "$*"; }
info() { printf "\033[1;34m[INFO]\033[0m %s\n" "$*"; }
ok()   { printf "\033[1;32m[OK]\033[0m   %s\n" "$*"; }
warn() { printf "\033[1;33m[WARN]\033[0m %s\n" "$*"; }
err()  { printf "\033[1;31m[ERR]\033[0m  %s\n" "$*" >&2; }

is_macos() { [[ "$(uname -s)" == "Darwin" ]]; }

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --ask) FORCE_ASK=true; shift ;;
      --) shift; break ;;
      *) EMAIL="$1"; shift ;;
    esac
  done
}

require_email() {
  if [[ -z "${EMAIL}" ]]; then
    warn "Usage: bash \$0 [--ask] \"you@example.com\""
    read -r -p "Enter email for key comment (default: user@localhost): " EMAIL_IN || true
    EMAIL="${EMAIL_IN:-user@localhost}"
  fi
}

ensure_ssh_dir() {
  mkdir -p "${HOME}/.ssh"
  chmod 700 "${HOME}/.ssh"
  ok "~/.ssh directory ready"
}

create_new_key_rsa() {
  local priv="${HOME}/.ssh/id_rsa"
  local pub="${priv}.pub"
  if [[ -e "$priv" || -e "$pub" ]]; then
    warn "A file named id_rsa already exists. Using a timestamped name."
    priv="${HOME}/.ssh/id_rsa_$(date +%Y%m%d_%H%M%S)"
    pub="${priv}.pub"
  fi
  info "Creating RSA-4096 keypair… (${priv})"
  ssh-keygen -t rsa -b 4096 -C "${EMAIL}" -f "${priv}"
  chmod 600 "${priv}"; chmod 644 "${pub}"
  KEY="$priv"; PUB="$pub"
  ok "Created new key: ${KEY}"
}

select_key() {
  # Build list of existing keys (bash 3.2-safe)
  local existing=()
  local pub priv
  for pub in "${HOME}/.ssh/"*.pub; do
    [[ -e "$pub" ]] || continue
    priv="${pub%.pub}"
    [[ -e "$priv" ]] || continue
    existing+=("$priv")
  done

  # Always show menu if --ask; otherwise show menu if no keys
  if [[ "$FORCE_ASK" == true || ${#existing[@]} -eq 0 ]]; then
    echo
    echo "  1) Create new RSA-4096 key  (recommended)"
    local idx=2
    local fp
    for priv in "${existing[@]}"; do
      fp="$(ssh-keygen -lf "${priv}.pub" | awk '{print $2,$3}')"
      echo "  $idx) Use $(basename "$priv")  [$fp]"
      idx=$((idx+1))
    done
    echo
    read -r -p "Select an option [1-$(( ${#existing[@]} + 1 ))]: " CHOICE

    if [[ "$CHOICE" == "1" ]]; then
      create_new_key_rsa
      return
    fi

    local sel_index=$((CHOICE - 2))
    if (( sel_index >= 0 && sel_index < ${#existing[@]} )); then
      KEY="${existing[$sel_index]}"
      PUB="${KEY}.pub"
      ok "Using existing key: ${KEY}"
      return
    fi

    if [[ ${#existing[@]} -eq 0 ]]; then
      err "Invalid selection and no existing keys. Aborting."
      exit 1
    fi

    if [[ "$FORCE_ASK" == true ]]; then
      err "Invalid selection. Aborting."
      exit 1
    fi
  fi

  # Auto-pick first existing key if not forced to ask
  if [[ -z "${KEY}" && ${#existing[@]} -gt 0 ]]; then
    KEY="${existing[0]}"; PUB="${KEY}.pub"
    ok "Using existing key: ${KEY}"
  fi

  # If still empty (no keys), offer to create
  if [[ -z "${KEY}" ]]; then
    warn "No SSH keys found in ~/.ssh"
    read -r -p "Create a new RSA-4096 key with '${EMAIL}'? (y/n): " RESP
    if [[ "${RESP}" =~ ^[Yy]$ ]]; then
      create_new_key_rsa
    else
      err "Aborting: no key selected or created."
      exit 1
    fi
  fi
}

ensure_agent_and_add() {
  if [[ -z "${SSH_AUTH_SOCK:-}" ]]; then eval "$(ssh-agent -s)" >/dev/null; fi
  if is_macos; then
    ssh-add --apple-use-keychain "${KEY}" 2>/dev/null || ssh-add -K "${KEY}" 2>/dev/null || ssh-add "${KEY}" || true
  else
    ssh-add "${KEY}" || true
  fi
  ok "Loaded key into ssh-agent"
}

ensure_config_blocks() {
  touch "${SSH_CONFIG}"; chmod 600 "${SSH_CONFIG}"

  # github.com block
  if grep -qE '^[Hh]ost[[:space:]]+github\.com' "${SSH_CONFIG}"; then
    sed -i.bak '/^Host github\.com$/,/^$/ s#^\([[:space:]]*IdentityFile[[:space:]]\).*#\1'"${KEY}"'#' "${SSH_CONFIG}" || true
  else
    info "Adding github.com block to ~/.ssh/config"
    {
      echo "Host github.com"
      echo "  HostName github.com"
      echo "  User git"
      echo "  IdentityFile ${KEY}"
      echo "  IdentitiesOnly yes"
      echo "  AddKeysToAgent yes"
      is_macos && echo "  UseKeychain yes"
      echo
    } >> "${SSH_CONFIG}"
  fi

  # github-443 block
  if grep -qE '^[Hh]ost[[:space:]]+github-443' "${SSH_CONFIG}"; then
    sed -i.bak '/^Host github-443$/,/^$/ s#^\([[:space:]]*IdentityFile[[:space:]]\).*#\1'"${KEY}"'#' "${SSH_CONFIG}" || true
  else
    info "Adding github-443 block (SSH over 443)"
    {
      echo "Host github-443"
      echo "  HostName ssh.github.com"
      echo "  User git"
      echo "  Port 443"
      echo "  IdentityFile ${KEY}"
      echo "  IdentitiesOnly yes"
      echo "  AddKeysToAgent yes"
      is_macos && echo "  UseKeychain yes"
      echo
    } >> "${SSH_CONFIG}"
  fi
  ok "~/.ssh/config updated for GitHub"
}

copy_pubkey() {
  if is_macos && command -v pbcopy >/dev/null 2>&1; then pbcopy < "${PUB}" && ok "Public key copied to clipboard (pbcopy)" && return; fi
  if command -v xclip >/dev/null 2>&1; then xclip -selection clipboard < "${PUB}" && ok "Public key copied (xclip)" && return; fi
  if command -v xsel  >/dev/null 2>&1; then xsel --clipboard < "${PUB}" && ok "Public key copied (xsel)" && return; fi
  warn "No clipboard tool found; manually copy from: ${PUB}"
}

open_github_keys_page() {
  local url="https://github.com/settings/keys"
  if is_macos && command -v open >/dev/null 2>&1; then open "${url}" && ok "Opened GitHub SSH keys page" && return; fi
  if command -v xdg-open >/dev/null 2>&1; then xdg-open "${url}" && ok "Opened GitHub SSH keys page (xdg-open)" && return; fi
  warn "Could not auto-open browser. Visit: ${url}"
}

print_fingerprint() {
  local fp; fp="$(ssh-keygen -lf "${PUB}" | awk '{print $2,$3}')"
  printf "\nYour public key fingerprint: "; bold "${fp}"
  printf "Ensure GitHub shows the same fingerprint when adding the key.\n\n"
}

# ---------- gh install via Homebrew ----------
gh_cli_check() {
  echo; info "Checking for GitHub CLI (gh)…"
  if command -v gh >/dev/null 2>&1; then
    ok "gh is installed ($(gh --version | head -n1))"
    return
  fi

  warn "gh not found. Installing with Homebrew…"
  if ! command -v brew >/dev/null 2>&1; then
    warn "Homebrew not found. Installing Homebrew first…"
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" || {
      err "Homebrew installation failed. Install manually: https://brew.sh/"
      return
    }
    eval "$(/opt/homebrew/bin/brew shellenv 2>/dev/null || /usr/local/bin/brew shellenv)"
    ok "Homebrew installed"
  fi

  if command -v brew >/dev/null 2>&1; then
    brew install gh || {
      err "brew install gh failed; install manually: https://cli.github.com/"
      return
    }
  fi

  if command -v gh >/dev/null 2>&1; then
    ok "gh installed successfully ($(gh --version | head -n1))"
  else
    err "gh installation failed. Please install manually: https://cli.github.com/"
  fi
}

gh_is_authenticated() {
  command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1
}

selected_fingerprint() {
  ssh-keygen -lf "${PUB}" | awk '{print $2}'
}

key_present_on_github() {
  if ! gh_is_authenticated; then return 2; fi
  local fp; fp="$(selected_fingerprint)"
  local matches
  matches="$(gh ssh-key list --json fingerprint --jq '.[].fingerprint' 2>/dev/null | grep -Fx "${fp}" || true)"
  [[ -n "${matches}" ]]
}

initial_auth_try() {
  info "Testing GitHub SSH on port 22…"
  if ssh -T git@github.com 2>&1 | grep -q "successfully authenticated"; then ok "GitHub SSH auth OK (22)"; return 0; fi
  warn "Port 22 failed; trying 443…"
  if ssh -T git@github-443 2>&1 | grep -q "successfully authenticated"; then ok "GitHub SSH auth OK (443)"; warn "Use remote: git@github-443:<owner>/<repo>.git if 22 stays blocked"; return 0; fi
  return 1
}

# ---------- Guided key add (only if missing) ----------
guided_add_key_if_missing() {
  if gh_is_authenticated && key_present_on_github; then
    ok "Selected key already on your GitHub account."
    return
  fi

  copy_pubkey
  print_fingerprint

  cat <<'TXT'
────────────────────────── Next Steps ──────────────────────────
1) Paste the clipboard into:
   GitHub → Settings → SSH and GPG keys → New SSH key → Save
2) After saving:
   • Type 'c' and press ENTER to run the SSH test.
   • Type 'q' and press ENTER to stop the retry loop.
────────────────────────────────────────────────────────────────
TXT

  # Now open the Keys page (after the instructions + fingerprint)
  read -r -p "Press ENTER to open GitHub SSH Keys settings in your default browser… " _
  open_github_keys_page

  local i ans
  for i in 1 2 3; do
    read -r -p "[PROMPT] Attempt $i — type 'c' to continue, 'q' to quit: " ans
    [[ "$ans" == "q" ]] && { warn "Stopping retries."; break; }
    [[ "$ans" != "c" ]] && { warn "Unrecognized input. Stopping retries."; break; }
    echo "[INFO] Attempt $i: testing 22 then 443…"
    if initial_auth_try; then return; fi
  done

  troubleshoot
}

# ---------- Troubleshooter ----------
troubleshoot() {
  echo
  echo "[INFO] step: Collecting diagnostics"
  echo "[INFO] command: ssh-add -l -E sha256"
  ssh-add -l -E sha256 || { echo "[INFO] command: ssh-add -l"; ssh-add -l || true; }
  echo

  echo "[INFO] step: Showing selected key and fingerprint"
  echo "  KEY=${KEY}"
  echo "  PUB=${PUB}"
  echo "  Fingerprint: $(ssh-keygen -lf "${PUB}" | awk '{print $2,$3}')"
  echo

  echo "[INFO] step: Showing GitHub blocks from ~/.ssh/config"
  echo "[INFO] command: awk (filtered github.com / github-443 blocks)"
  awk '/^Host github\.com$/{p=1} p&&NF==0{p=0} p; /^Host github-443$/{q=1} q&&NF==0{q=0} q' "${SSH_CONFIG}" || true
  echo

  echo "[INFO] step: Running verbose SSH to capture handshake/auth"
  echo "[INFO] command: ssh -vvT -o IdentitiesOnly=yes -i \"${KEY}\" git@github.com > ${VERBOSE_LOG} 2>&1"
  (ssh -vvT -o IdentitiesOnly=yes -i "${KEY}" git@github.com || true) &> "${VERBOSE_LOG}"
  echo "[INFO] step: Tail of verbose log (${VERBOSE_LOG}):"
  tail -n 40 "${VERBOSE_LOG}" || true
  echo

  cat <<'HINTS'
──────────────────────── Hints & Next Steps ────────────────────────
1) Permission denied (publickey)?
   - You may not have added THIS public key to your GitHub account.
   - Re-add it: cat ~/.ssh/<yourkey>.pub  → copy → GitHub Settings → SSH keys
   - Confirm fingerprint: ssh-keygen -lf ~/.ssh/<yourkey>.pub

2) Wrong key being offered?
   - Ensure ~/.ssh/config for 'github.com' has:
       IdentityFile <your private key path>
       IdentitiesOnly yes
   - Reload the agent:
       eval "$(ssh-agent -s)"; ssh-add -D; ssh-add <your private key>
       ssh-add -l -E sha256  # confirm fingerprint

3) Port 22 blocked by network?
   - Use the 443 host:
       ssh -T git@github-443
   - Optional for repos:
       git remote set-url origin git@github-443:<owner>/<repo>.git

4) File permissions too open?
   - chmod 700 ~/.ssh
   - chmod 600 ~/.ssh/<private_key>
   - chmod 644 ~/.ssh/<public_key>

5) Multiple accounts?
   - Make sure you added the key to the SAME GitHub account you’re testing with.
────────────────────────────────────────────────────────────────────
HINTS
}

enable_ssh_signing() {
  info "Enabling SSH commit/tag signing globally…"
  git config --global gpg.format ssh
  git config --global user.signingkey "$(cat "${PUB}")"
  git config --global commit.gpgsign true
  ok "SSH signing enabled (global)"
}

maybe_update_remote() {
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    local remote; remote="$(git remote get-url origin 2>/dev/null || true)"
    if [[ "${remote}" =~ ^https://github\.com/(.+/[^/]+)(\.git)?$ ]]; then
      local path="${BASH_REMATCH[1]}"
      info "Converting remote from HTTPS to SSH: ${remote}"
      git remote set-url origin "git@github.com:${path}.git"
      ok "Updated origin → git@github.com:${path}.git"
    else
      ok "Remote 'origin' unchanged: ${remote:-none}"
    fi
  else
    warn "Not inside a Git repo; skipping remote update."
  fi
}

final_check() {
  echo; info "Final GitHub checks…"
  if ssh -T git@github.com 2>&1 | grep -q "successfully authenticated"; then
    ok "GitHub SSH authentication works 🎉"
  else
    warn "SSH auth still failing. Run: ssh -vT git@github.com"
  fi
  if command -v gh >/dev/null 2>&1; then
    if gh auth status >/dev/null 2>&1; then
      ok "GitHub CLI authenticated ✅"
    else
      warn "GitHub CLI not logged in. Run: gh auth login"
    fi
  fi
}

main() {
  parse_args "$@"
  require_email
  ensure_ssh_dir
  select_key
  ensure_agent_and_add
  ensure_config_blocks
  gh_cli_check

  if initial_auth_try; then
    ok "Auth already working."
  else
    guided_add_key_if_missing
  fi

  enable_ssh_signing
  maybe_update_remote
  final_check

  printf "\nTry a signed commit:\n"
  printf "  echo test >> README.md && git add README.md && git commit -S -m \"chore: ssh signing test\" && git push\n\n"
}

main "$@"