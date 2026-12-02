#!/usr/bin/env bash
# Back up everything reachable for a GitHub user, either through an
# authenticated `gh` session (private data included) or anonymously via the
# public REST API (public data only).

set -uo pipefail

API="https://api.github.com"
MODE=""
USER_LOGIN=""
OUT_DIR=""
INCLUDE_ISSUES=1
INCLUDE_RELEASES=1
INCLUDE_STARRED_CLONES=0
INCLUDE_FORKS=1
FAILURES=0
# Credentials come from gh's helper so the token never appears in argv or .git/config.
GIT_AUTH=(-c credential.helper=)

if [[ -t 1 ]]; then
  C_B=$'\033[1m'; C_G=$'\033[32m'; C_Y=$'\033[33m'; C_R=$'\033[31m'; C_C=$'\033[36m'; C_0=$'\033[0m'
else
  C_B=""; C_G=""; C_Y=""; C_R=""; C_C=""; C_0=""
fi

info()  { printf '%s==>%s %s\n' "$C_C" "$C_0" "$*"; }
ok()    { printf '%s ok%s %s\n' "$C_G" "$C_0" "$*"; }
warn()  { printf '%s !!%s %s\n' "$C_Y" "$C_0" "$*" >&2; }
fail()  { printf '%s xx%s %s\n' "$C_R" "$C_0" "$*" >&2; FAILURES=$((FAILURES + 1)); }
die()   { printf '%serror:%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Run with no options for an interactive prompt.

Options:
  -a, --auth             Use the authenticated gh session (includes private data)
  -u, --user USER|URL    Back up public data for a username or github.com URL
  -o, --output DIR       Output directory (default: ./github-backup-USER-TIMESTAMP)
      --no-issues        Skip issues, pull requests and comments
      --no-releases      Skip release assets
      --no-forks         Skip cloning forked repositories
      --clone-starred    Also mirror-clone every starred repository
  -h, --help             Show this help

Environment:
  GITHUB_TOKEN           Optional token for public mode (raises the rate limit)
EOF
}

# Fed to curl via -H @<(...) so the token stays out of the process list.
auth_header() {
  local token="${GH_TOKEN_VALUE:-${GITHUB_TOKEN:-}}"
  [[ -n "$token" ]] && printf 'Authorization: Bearer %s\n' "$token"
  return 0
}

need() { command -v "$1" >/dev/null 2>&1 || die "missing dependency: $1"; }

# Prints the JSON body of a GET request. With --paginate, prints one JSON
# array containing every page merged.
api() {
  local paginate=0
  if [[ "${1:-}" == "--paginate" ]]; then paginate=1; shift; fi
  local path="$1"

  if [[ "$MODE" == "auth" ]]; then
    if (( paginate )); then
      gh api --paginate "$path" 2>/dev/null | jq -s 'add // []'
    else
      gh api "$path" 2>/dev/null
    fi
    return
  fi

  local sep="?"; [[ "$path" == *"?"* ]] && sep="&"

  if (( ! paginate )); then
    curl -fsSL -H @<(auth_header) -H "Accept: application/vnd.github+json" "$API/$path"
    return
  fi

  local page=1 body pages=""
  while :; do
    body=$(curl -fsSL -H @<(auth_header) -H "Accept: application/vnd.github+json" \
      "$API/$path${sep}per_page=100&page=$page") || return 1
    local n; n=$(jq 'if type=="array" then length else 0 end' <<<"$body" 2>/dev/null)
    [[ "${n:-0}" == 0 ]] && break
    pages+="$body"$'\n'
    page=$((page + 1))
  done
  jq -s 'add // []' <<<"$pages"
}

save() {
  local dest="$1" path="$2" flag="${3:-}"
  mkdir -p "$(dirname "$dest")"
  local data
  if data=$(api $flag "$path") && [[ -n "$data" ]]; then
    printf '%s\n' "$data" | jq . >"$dest" 2>/dev/null || printf '%s\n' "$data" >"$dest"
    return 0
  fi
  fail "could not fetch $path"
  return 1
}

# For endpoints that need extra token scopes or may not exist for every user.
save_opt() {
  local data
  data=$(api $3 "$2" 2>/dev/null) && [[ -n "$data" ]] || return 0
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "$data" | jq . >"$1" 2>/dev/null || printf '%s\n' "$data" >"$1"
}

clone_url() {
  local full_name="$1" suffix="${2:-}"
  printf 'https://github.com/%s%s.git' "$full_name" "$suffix"
}

sizes() {
  printf '(%s, total %s)' "$(du -sh "$1" 2>/dev/null | cut -f1)" "$(du -sh "$OUT_DIR" 2>/dev/null | cut -f1)"
}

mirror() {
  local url="$1" dest="$2" label="$3"
  if [[ -d "$dest" ]]; then
    if git "${GIT_AUTH[@]}" -C "$dest" remote update --prune >/dev/null 2>&1; then ok "updated $label $(sizes "$dest")"; else fail "update failed: $label"; fi
  else
    mkdir -p "$(dirname "$dest")"
    if GIT_TERMINAL_PROMPT=0 git "${GIT_AUTH[@]}" clone --mirror --quiet "$url" "$dest" 2>/dev/null; then
      ok "cloned $label $(sizes "$dest")"
    else
      return 1
    fi
  fi
}

parse_user() {
  local input="$1"
  input="${input#http://}"; input="${input#https://}"; input="${input#www.}"
  input="${input#github.com/}"; input="${input#@}"
  input="${input%%/*}"
  [[ "$input" =~ ^[A-Za-z0-9-]+$ ]] || die "not a valid GitHub username: $1"
  printf '%s' "$input"
}

ask_yn() {
  local prompt="$1" default="$2" reply
  read -r -p "$prompt [$( [[ $default == y ]] && echo Y/n || echo y/N )] " reply </dev/tty
  reply="${reply:-$default}"
  [[ "$reply" =~ ^[Yy] ]]
}

interactive() {
  printf '\n%sGitHub Backup%s\n\n' "$C_B" "$C_0"
  local gh_ok=0 gh_user=""
  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    gh_ok=1; gh_user=$(gh api user --jq .login 2>/dev/null)
  fi

  echo "How do you want to back up?"
  if (( gh_ok )); then
    echo "  1) Authenticated as ${C_B}$gh_user${C_0} via gh (everything, including private)"
  else
    echo "  1) Authenticated via gh (not logged in: run 'gh auth login' first)"
  fi
  echo "  2) Public data for any username or profile URL"
  local choice
  read -r -p "Choice [$( (( gh_ok )) && echo 1 || echo 2 )]: " choice </dev/tty
  choice="${choice:-$( (( gh_ok )) && echo 1 || echo 2 )}"

  case "$choice" in
    1) (( gh_ok )) || die "gh is not authenticated; run 'gh auth login'"; MODE="auth" ;;
    2) local who; read -r -p "GitHub username or URL: " who </dev/tty
       USER_LOGIN=$(parse_user "$who"); MODE="public" ;;
    *) die "invalid choice" ;;
  esac

  local default_out="./github-backup-${USER_LOGIN:-$gh_user}-$(date +%Y%m%d-%H%M%S)"
  read -r -p "Output directory [$default_out]: " OUT_DIR </dev/tty
  OUT_DIR="${OUT_DIR:-$default_out}"
  # read does not perform tilde expansion
  [[ "$OUT_DIR" == "~" || "$OUT_DIR" == "~/"* ]] && OUT_DIR="$HOME${OUT_DIR:1}"

  ask_yn "Include issues, pull requests and comments? (slow for big accounts)" y || INCLUDE_ISSUES=0
  ask_yn "Download release assets?" y || INCLUDE_RELEASES=0
  ask_yn "Clone forked repositories?" y || INCLUDE_FORKS=0
  ask_yn "Also mirror-clone every starred repository? (can be huge)" n && INCLUDE_STARRED_CLONES=1
  echo
}

backup_repo_extras() {
  local full="$1" dir="$2" has_issues="$3"
  local meta="$dir/metadata"
  mkdir -p "$meta"

  save "$meta/labels.json" "repos/$full/labels" --paginate >/dev/null
  save "$meta/milestones.json" "repos/$full/milestones?state=all" --paginate >/dev/null
  save_opt "$meta/releases.json" "repos/$full/releases" --paginate >/dev/null

  if (( INCLUDE_ISSUES )) && [[ "$has_issues" == "true" ]]; then
    save "$meta/issues.json" "repos/$full/issues?state=all" --paginate >/dev/null
    save "$meta/issue-comments.json" "repos/$full/issues/comments" --paginate >/dev/null
    save "$meta/pull-review-comments.json" "repos/$full/pulls/comments" --paginate >/dev/null
  fi
  if (( INCLUDE_ISSUES )); then
    save "$meta/pulls.json" "repos/$full/pulls?state=all" --paginate >/dev/null
  fi

  if [[ "$MODE" == "auth" ]]; then
    api --paginate "repos/$full/hooks" >"$meta/webhooks.json" 2>/dev/null || rm -f "$meta/webhooks.json"
    api --paginate "repos/$full/collaborators" >"$meta/collaborators.json" 2>/dev/null || rm -f "$meta/collaborators.json"
    api "repos/$full/actions/secrets" 2>/dev/null | jq '[.secrets[]?.name]' >"$meta/secret-names.json" 2>/dev/null || rm -f "$meta/secret-names.json"
    api "repos/$full/actions/variables" >"$meta/variables.json" 2>/dev/null || rm -f "$meta/variables.json"
    api --paginate "repos/$full/keys" >"$meta/deploy-keys.json" 2>/dev/null || rm -f "$meta/deploy-keys.json"
  fi

  if (( INCLUDE_RELEASES )) && [[ -s "$meta/releases.json" ]]; then
    while IFS=$'\t' read -r tag name url; do
        local dest="$dir/releases/$tag/$name"
        [[ -f "$dest" ]] && continue
        mkdir -p "$(dirname "$dest")"
        curl -fsSL -H @<(auth_header) -H "Accept: application/octet-stream" -o "$dest" "$url" ||
          { fail "asset $full@$tag/$name"; rm -f "$dest"; }
      done < <(jq -r '.[] | .tag_name as $t | .assets[]? | [$t, .name, .url] | @tsv' "$meta/releases.json")
  fi
}

backup_repos() {
  local list="$1" kind="$2"
  local count; count=$(jq length "$list")
  info "$kind: $count repositories"
  local i=0
  while IFS=$'\t' read -r full fork has_wiki has_issues size; do
      i=$((i + 1))
      if [[ "$fork" == "true" ]] && (( ! INCLUDE_FORKS )); then continue; fi
      printf '%s[%d/%d]%s %s\n' "$C_B" "$i" "$count" "$C_0" "$full"
      local dir="$OUT_DIR/$kind/$full"
      if [[ "$size" == "0" ]]; then
        warn "empty repository, skipping clone: $full"
      else
        mirror "$(clone_url "$full")" "$dir/repo.git" "$full" </dev/null || fail "clone failed: $full"
      fi
      if [[ "$has_wiki" == "true" ]]; then
        mirror "$(clone_url "$full" .wiki)" "$dir/wiki.git" "$full wiki" </dev/null 2>/dev/null || true
      fi
      backup_repo_extras "$full" "$dir" "$has_issues" </dev/null
    done < <(jq -r '.[] | [.full_name, .fork, .has_wiki, .has_issues, .size] | @tsv' "$list")
}

backup_gists() {
  info "Gists"
  local list="$OUT_DIR/account/gists.json"
  if [[ "$MODE" == "auth" ]]; then save "$list" "gists" --paginate >/dev/null
  else save "$list" "users/$USER_LOGIN/gists" --paginate >/dev/null; fi
  [[ -s "$list" ]] || return
  while read -r id; do
    mirror "https://gist.github.com/$id.git" "$OUT_DIR/gists/$id.git" "gist $id" </dev/null || fail "gist $id"
    save "$OUT_DIR/gists/$id.comments.json" "gists/$id/comments" --paginate >/dev/null </dev/null
  done < <(jq -r '.[] | .id' "$list")
}

backup_account() {
  info "Account data"
  local a="$OUT_DIR/account"
  mkdir -p "$a"
  if [[ "$MODE" == "auth" ]]; then
    save "$a/profile.json" "user"
    save_opt "$a/emails.json" "user/emails" --paginate
    # user/keys and user/gpg_keys need read:public_key / read:gpg_key; the public endpoints do not.
    api --paginate "user/keys" >/dev/null 2>&1 \
      && save "$a/ssh-keys.json" "user/keys" --paginate \
      || save "$a/ssh-keys.json" "users/$USER_LOGIN/keys" --paginate
    api --paginate "user/gpg_keys" >/dev/null 2>&1 \
      && save "$a/gpg-keys.json" "user/gpg_keys" --paginate \
      || save "$a/gpg-keys.json" "users/$USER_LOGIN/gpg_keys" --paginate
    save_opt "$a/ssh-signing-keys.json" "user/ssh_signing_keys" --paginate
    save "$a/orgs.json" "user/orgs" --paginate
    save_opt "$a/teams.json" "user/teams" --paginate
    save_opt "$a/blocks.json" "user/blocks" --paginate
    save "$a/subscriptions.json" "user/subscriptions" --paginate
    save_opt "$a/social-accounts.json" "user/social_accounts" --paginate
    save_opt "$a/migrations.json" "user/migrations" --paginate
  else
    save "$a/profile.json" "users/$USER_LOGIN"
    save "$a/orgs.json" "users/$USER_LOGIN/orgs" --paginate
    save "$a/ssh-keys.json" "users/$USER_LOGIN/keys" --paginate
    save "$a/gpg-keys.json" "users/$USER_LOGIN/gpg_keys" --paginate
    save "$a/subscriptions.json" "users/$USER_LOGIN/subscriptions" --paginate
    save_opt "$a/social-accounts.json" "users/$USER_LOGIN/social_accounts" --paginate
  fi
  save "$a/followers.json" "users/$USER_LOGIN/followers" --paginate
  save "$a/following.json" "users/$USER_LOGIN/following" --paginate
  save "$a/starred.json" "users/$USER_LOGIN/starred" --paginate
  save_opt "$a/events-public.json" "users/$USER_LOGIN/events/public" --paginate
  curl -fsSL -o "$a/avatar.png" "https://github.com/$USER_LOGIN.png" || fail "avatar"

  local readme="$a/profile-readme.md"
  api "repos/$USER_LOGIN/$USER_LOGIN/readme" 2>/dev/null | jq -r '.content // empty' | base64 --decode >"$readme" 2>/dev/null
  [[ -s "$readme" ]] || rm -f "$readme"
}

main() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -a|--auth) MODE="auth" ;;
      -u|--user) MODE="public"; USER_LOGIN=$(parse_user "${2:-}"); shift ;;
      -o|--output) OUT_DIR="${2:-}"; shift ;;
      --no-issues) INCLUDE_ISSUES=0 ;;
      --no-releases) INCLUDE_RELEASES=0 ;;
      --no-forks) INCLUDE_FORKS=0 ;;
      --clone-starred) INCLUDE_STARRED_CLONES=1 ;;
      -h|--help) usage; exit 0 ;;
      *) usage; die "unknown option: $1" ;;
    esac
    shift
  done

  need git; need jq; need curl
  [[ -z "$MODE" ]] && interactive

  if [[ "$MODE" == "auth" ]]; then
    need gh
    gh auth status >/dev/null 2>&1 || die "gh is not authenticated; run 'gh auth login'"
    GH_TOKEN_VALUE=$(gh auth token) || die "could not read gh token"
    GIT_AUTH=(-c credential.helper= -c 'credential.helper=!gh auth git-credential')
    USER_LOGIN=$(gh api user --jq .login) || die "could not resolve authenticated user"
  else
    api "users/$USER_LOGIN" >/dev/null || die "user not found or rate limited: $USER_LOGIN"
    [[ -z "${GITHUB_TOKEN:-}" ]] && warn "no GITHUB_TOKEN set: anonymous API is limited to 60 requests/hour"
  fi

  OUT_DIR="${OUT_DIR:-./github-backup-$USER_LOGIN-$(date +%Y%m%d-%H%M%S)}"
  umask 077
  mkdir -p "$OUT_DIR"
  info "Backing up ${C_B}$USER_LOGIN${C_0} ($MODE mode) to $OUT_DIR"

  backup_account

  local repos="$OUT_DIR/account/repos.json"
  if [[ "$MODE" == "auth" ]]; then
    save "$repos" "user/repos?affiliation=owner" --paginate >/dev/null
  else
    save "$repos" "users/$USER_LOGIN/repos?type=owner" --paginate >/dev/null
  fi
  [[ -s "$repos" ]] && backup_repos "$repos" repos

  if [[ "$MODE" == "auth" ]]; then
    local shared="$OUT_DIR/account/repos-collaborator-and-org.json"
    save "$shared" "user/repos?affiliation=collaborator,organization_member" --paginate >/dev/null
    [[ -s "$shared" ]] && backup_repos "$shared" repos-shared
  fi

  backup_gists

  if (( INCLUDE_STARRED_CLONES )) && [[ -s "$OUT_DIR/account/starred.json" ]]; then
    local saved_issues=$INCLUDE_ISSUES saved_releases=$INCLUDE_RELEASES
    INCLUDE_ISSUES=0; INCLUDE_RELEASES=0
    backup_repos "$OUT_DIR/account/starred.json" starred
    INCLUDE_ISSUES=$saved_issues; INCLUDE_RELEASES=$saved_releases
  fi

  printf '%s\n' "{\"user\":\"$USER_LOGIN\",\"mode\":\"$MODE\",\"finished_at\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}" >"$OUT_DIR/backup-info.json"

  echo
  if (( FAILURES )); then
    warn "Finished with $FAILURES failure(s). Output: $OUT_DIR"
  else
    ok "Backup complete: $OUT_DIR ($(du -sh "$OUT_DIR" 2>/dev/null | cut -f1))"
  fi
  if [[ "$MODE" == "auth" ]]; then
    info "Not available via API: Discussions, Projects (v2), Actions logs/artifacts. For a full GitHub-made archive run:"
    echo "     gh api -X POST user/migrations -f 'repositories[]=OWNER/REPO' -F lock_repositories=false"
  fi
}

main "$@"
