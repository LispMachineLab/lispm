#!/bin/sh
# Exercise install.sh's real dependency gate with isolated local Git fixtures.
# No user profile, installed application or network service is used.  EMACS
# selects the batch Emacs; fixture commits intentionally have local test authors.
set -eu

source_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
test_root=$(mktemp -d "${TMPDIR:-/tmp}/lispm-install-safety.XXXXXX")
trap 'rm -rf "$test_root"' 0
trap 'exit 130' INT TERM
test_emacs=${EMACS:-emacs}
test_emacs=$(command -v "$test_emacs")

# Use only install.sh's definitions, preserving the production entry point.
sed '/^main "\$@"$/d' "$source_root/install.sh" >"$test_root/functions.sh"

# Platform checks run before any installation, including under Rosetta.
# The generated definitions call these platform stubs indirectly.
# shellcheck disable=SC1091,SC2329
(
  . "$test_root/functions.sh"
  uname() { printf '%s\n' arm64; }
  sw_vers() { printf '%s\n' 14.0; }
  check_mac
  [ "$ARCH" = arm64 ]
)
# shellcheck disable=SC1091,SC2329
(
  . "$test_root/functions.sh"
  uname() { printf '%s\n' x86_64; }
  sysctl() { printf '%s\n' 1; }
  sw_vers() { printf '%s\n' 14.0; }
  check_mac
  [ "$ARCH" = arm64 ]
)
# shellcheck disable=SC1091,SC2329
if (
  . "$test_root/functions.sh"
  uname() { printf '%s\n' x86_64; }
  sysctl() { printf '%s\n' 0; }
  check_mac
) >"$test_root/intel.out" 2>&1; then
  printf '%s\n' 'FAIL: Intel Mac was accepted' >&2
  exit 1
fi
grep -q 'Intel Macs are no longer officially supported' "$test_root/intel.out"
printf '%s\n' 'PASS: Apple silicon and Rosetta accepted; Intel Mac rejected'

# Isolate Git configuration and the batch Emacs cache/config directories.
# The production check sets user-emacs-directory and package-user-dir itself.
mkdir -p "$test_root/user" "$test_root/remotes"
export XDG_CONFIG_HOME="$test_root/user/config"
export XDG_CACHE_HOME="$test_root/user/cache"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE EMACSLOADPATH

# Commit all fixture sources with deterministic local identity and no signing.
fixture_commit() {
  git -C "$1" add .
  git -C "$1" -c user.name='LispM test' -c user.email='test@invalid' \
    -c commit.gpgsign=false commit -q -m "$2"
}

# Make a main-branch origin in a local directory, with no remote mutations.
fixture_repository() {
  mkdir -p "$1"
  git -C "$1" init -q -b main
}

# Write a constrained dependency in this fixture, its version in source.
fixture_ui() {
  mkdir -p "$1"
  cat >"$1/lispm-ui.el" <<EOF
;;; lispm-ui.el --- Test UI -*- lexical-binding: t; -*-
;; Version: $2
;; Package-Requires: ((emacs "30.1"))
;;; Code:
(provide 'lispm-ui)
;;; lispm-ui.el ends here
EOF
}

fixture_agent() {
  mkdir -p "$1"
  cat >"$1/lispm.el" <<EOF
;;; lispm.el --- Test Agent -*- lexical-binding: t; -*-
;; Version: $2
;; Package-Requires: ((emacs "30.1"))
;;; Code:
(provide 'lispm)
;;; lispm.el ends here
EOF
  cat >"$1/lispm-agents-work.el" <<'EOF'
;;; lispm-agents-work.el --- Test Agent Work -*- lexical-binding: t; -*-
(provide 'lispm-agents-work)
;;; lispm-agents-work.el ends here
EOF
}

# The candidate deliberately has a top-level error before its literal manifest.
# A correct preflight reads data; it never evaluates the incoming dependency file.
fixture_manifest() {
  cat >"$1/desktop/lisp/lispm-desktop-deps.el" <<EOF
;;; lispm-desktop-deps.el --- Test manifest -*- lexical-binding: t; -*-
(error "The candidate manifest must never be evaluated")
(defconst lispm-desktop-deps
  '((lispm-ui :checkout "lispm-ui" :monorepo-dir "sdk" :lisp-dir "sdk" :version "$2")
    (lispm :checkout "lispm-agent" :monorepo-dir "agent/lisp" :lisp-dir "agent/lisp"
           :needs "lispm-agents-work" :version "$2")))
EOF
}

ui_origin=$test_root/remotes/lispm-ui.git
fixture_repository "$ui_origin"
fixture_ui "$ui_origin" 0.6.0
fixture_commit "$ui_origin" old
git -C "$ui_origin" tag v0.6.0
fixture_ui "$ui_origin" 0.7.0
fixture_commit "$ui_origin" new
git -C "$ui_origin" tag v0.7.0

lispm_origin=$test_root/remotes/lispm.git
fixture_repository "$lispm_origin"
mkdir -p "$lispm_origin/desktop/lisp"
printf 'desktop/elpa/\n' >"$lispm_origin/.gitignore"
printf 'original\n' >"$lispm_origin/desktop/desktop.txt"
fixture_ui "$lispm_origin/sdk" 0.6.0
fixture_agent "$lispm_origin/agent/lisp" 0.6.0
fixture_manifest "$lispm_origin" 0.6.0
fixture_commit "$lispm_origin" old
git -C "$lispm_origin" tag v0.1.0
desktop_old=$(git -C "$lispm_origin" rev-parse HEAD)
fixture_ui "$lispm_origin/sdk" 0.7.0
fixture_agent "$lispm_origin/agent/lisp" 0.7.0
fixture_manifest "$lispm_origin" 0.7.0
cp "$source_root/lisp/lispm-desktop-update-safety.el" \
   "$source_root/lisp/lispm-desktop-store-installer.el" "$lispm_origin/desktop/lisp/"
printf 'new release\n' >"$lispm_origin/desktop/new-file.txt"
fixture_commit "$lispm_origin" new
git -C "$lispm_origin" tag v0.2.0
desktop_new=$(git -C "$lispm_origin" rev-parse HEAD)

# The external sibling participates in the real production fetch loop.
for project in lispm-browser; do
  fixture_repository "$test_root/remotes/$project.git"
  printf 'fixture\n' >"$test_root/remotes/$project.git/source.txt"
  fixture_commit "$test_root/remotes/$project.git" initial
  git -C "$test_root/remotes/$project.git" tag v0.1.0
done

# Prepare an installed old monorepo following main under sys/lispm.
fixture_profile() {
  fixture_home=$test_root/$1
  mkdir -p "$fixture_home/sys" "$fixture_home/user"
  git clone -q "$lispm_origin" "$fixture_home/sys/lispm"
  git -C "$fixture_home/sys/lispm" checkout -q -B main v0.1.0
}

# Install a package descriptor/autoload file so real package-initialize selects
# this profile package before the monorepo layer, as the reported failure did.
fixture_active_ui() {
  active_ui=$fixture_home/user/elpa/lispm-ui
  mkdir -p "$(dirname "$active_ui")"
  git clone -q "$ui_origin" "$active_ui"
  git -C "$active_ui" checkout -q --detach "v$1"
  cat >"$active_ui/lispm-ui-pkg.el" <<EOF
(define-package "lispm-ui" "$1" "Test UI" '((emacs "30.1")))
EOF
  cat >"$active_ui/lispm-ui-autoloads.el" <<'EOF'
;;; -*- lexical-binding: t; -*-
(add-to-list 'load-path
             (directory-file-name
              (file-name-directory (or load-file-name buffer-file-name))))
EOF
}

# Run the unchanged production fetch orchestration against local fixture URLs.
# The sourced production functions consume these shell variables.
# shellcheck disable=SC1091,SC2034
fixture_update() (
  . "$test_root/functions.sh"
  LISPM_HOME=$fixture_home
  SYS_DIR=$LISPM_HOME/sys
  USER_DIR=$LISPM_HOME/user
  LISPM_REPO=$SYS_DIR/lispm
  DESKTOP=$LISPM_REPO/desktop
  REPOSITORIES=$test_root/remotes
  EMACS_PROGRAM=$test_emacs
  prepare_user_dir
  fetch_projects
)

# Fail with a case-specific assertion while preserving the captured explanation.
assert_head() {
  [ "$(git -C "$fixture_home/sys/lispm" rev-parse HEAD)" = "$1" ] || {
    cat "$fixture_home/run.log" >&2
    printf 'Unexpected LispM HEAD in %s\n' "$fixture_home" >&2
    exit 1
  }
}

fixture_profile dirty-active-ui
fixture_active_ui 0.6.0
printf '\n;; Local preview must survive.\n' >>"$active_ui/lispm-ui.el"
printf 'untracked preview\n' >"$active_ui/lispm-ui-field.el"
cp "$active_ui/lispm-ui.el" "$fixture_home/source-before.el"
active_before=$(git -C "$active_ui" rev-parse HEAD)
if fixture_update >"$fixture_home/run.log" 2>&1; then
  printf 'Dirty old active UI unexpectedly permitted Desktop update\n' >&2
  exit 1
fi
assert_head "$desktop_old"
[ "$(git -C "$active_ui" rev-parse HEAD)" = "$active_before" ]
cmp "$active_ui/lispm-ui.el" "$fixture_home/source-before.el"
[ "$(cat "$active_ui/lispm-ui-field.el")" = 'untracked preview' ]
grep -q 'needs version 0.7.0' "$fixture_home/run.log"
printf 'PASS dirty old active package blocks Desktop despite updated monorepo candidate\n'

fixture_profile clean-old-active-ui
fixture_active_ui 0.6.0
if fixture_update >"$fixture_home/run.log" 2>&1; then
  printf 'Old active UI unexpectedly permitted Desktop update\n' >&2
  exit 1
fi
assert_head "$desktop_old"
grep -q 'needs version 0.7.0' "$fixture_home/run.log"
printf 'PASS old clean active package is not misrepresented as compatible\n'

fixture_profile new-active-ui
fixture_active_ui 0.7.0
fixture_update >"$fixture_home/run.log" 2>&1 || { cat "$fixture_home/run.log" >&2; exit 1; }
assert_head "$desktop_new"
printf 'PASS compatible active package permits Desktop update\n'

fixture_profile monorepo-only
fixture_update >"$fixture_home/run.log" 2>&1 || { cat "$fixture_home/run.log" >&2; exit 1; }
assert_head "$desktop_new"
[ ! -e "$fixture_home/lispm-agent" ]
[ ! -e "$fixture_home/lispm-desktop" ]
[ -d "$fixture_home/sys/lispm/agent/lisp" ]
[ -d "$fixture_home/sys/lispm-browser/.git" ]
[ -f "$fixture_home/user/init.el" ]
[ -f "$fixture_home/user/early-init.el" ]
printf 'PASS monorepo update completes under sys/ and user/ without separate lispm-agent checkout\n'

fixture_profile dirty-desktop
printf 'local Desktop edit\n' >"$fixture_home/sys/lispm/desktop/desktop.txt"
if fixture_update >"$fixture_home/run.log" 2>&1; then
  printf 'Dirty Desktop unexpectedly updated\n' >&2
  exit 1
fi
assert_head "$desktop_old"
[ "$(cat "$fixture_home/sys/lispm/desktop/desktop.txt")" = 'local Desktop edit' ]
printf 'PASS tracked Desktop changes remain untouched\n'

fixture_profile untracked-desktop
printf 'local new file\n' >"$fixture_home/sys/lispm/desktop/new-file.txt"
if fixture_update >"$fixture_home/run.log" 2>&1; then
  printf 'Desktop update unexpectedly overwrote an untracked file\n' >&2
  exit 1
fi
assert_head "$desktop_old"
[ "$(cat "$fixture_home/sys/lispm/desktop/new-file.txt")" = 'local new file' ]
printf 'PASS untracked Desktop collision is rejected before advancement\n'

# A genuinely new installation may fetch before an Emacs executable exists.
fixture_home=$test_root/fresh
mkdir -p "$fixture_home"
saved_emacs=$test_emacs
test_emacs=$test_root/no-emacs-yet
fixture_update >"$fixture_home/run.log" 2>&1 || { cat "$fixture_home/run.log" >&2; exit 1; }
test_emacs=$saved_emacs
assert_head "$desktop_new"
[ ! -e "$fixture_home/lispm-agent" ]
[ ! -e "$fixture_home/lispm-desktop" ]
printf 'PASS fresh install still fetches before its Emacs is installed\n'

# Verify check_tools times out instead of looping forever when CLT is missing,
# and fetch_project surfaces git clone stderr instead of swallowing it.
mock_bin=$test_root/mock-bin
mkdir -p "$mock_bin"
cat >"$mock_bin/xcode-select" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$mock_bin/xcode-select"
# shellcheck disable=SC1091
if (
  PATH="$mock_bin:$PATH"
  LISPM_XCODE_TIMEOUT=0
  export PATH LISPM_XCODE_TIMEOUT
  . "$test_root/functions.sh"
  check_tools
) >"$test_root/xcode-timeout.log" 2>&1; then
  printf 'check_tools unexpectedly succeeded without CLT\n' >&2
  exit 1
fi
grep -q 'timed out waiting' "$test_root/xcode-timeout.log"
printf 'PASS check_tools enforces timeout when Command Line Tools never arrive\n'

# shellcheck disable=SC1091
if (
  LISPM_HOME=$test_root/bad-clone
  SYS_DIR=$LISPM_HOME/sys
  mkdir -p "$LISPM_HOME"
  LISPM_GITHUB_URL="file://$test_root/does-not-exist"
  export LISPM_HOME SYS_DIR LISPM_GITHUB_URL
  . "$test_root/functions.sh"
  fetch_project missing-repo
) >"$test_root/clone-err.log" 2>&1; then
  printf 'fetch_project unexpectedly succeeded on missing repo\n' >&2
  exit 1
fi
grep -q 'could not clone missing-repo:' "$test_root/clone-err.log"
printf 'PASS fetch_project surfaces git clone stderr and honors LISPM_GITHUB_URL\n'

# Legacy ~/.lispm/lispm-desktop -> ~/.lispm/user migration safety & idempotency.
legacy_home=$test_root/legacy-upgrade
legacy_dir=$legacy_home/lispm-desktop
fixture_repository "$legacy_dir"
mkdir -p "$legacy_dir/lisp"
printf ';;; tracked init\n' >"$legacy_dir/init.el"
printf ';;; tracked early\n' >"$legacy_dir/early-init.el"
printf ';;; tracked lisp\n' >"$legacy_dir/lisp/lispm-desktop.el"
fixture_commit "$legacy_dir" "legacy desktop"
# Add realistic untracked user state, spaces, symlinks, and mixed ELPA packages.
printf '(setq custom-test t)\n' >"$legacy_dir/custom.el"
printf '(setq personal-test t)\n' >"$legacy_dir/personal.el"
mkdir -p "$legacy_dir/lispm/sessions" "$legacy_dir/lispm-auth" "$legacy_dir/lispm-store"
printf 'session history\n' >"$legacy_dir/lispm/sessions/my chat.org"
printf 'encrypted vault\n' >"$legacy_dir/lispm-auth/vault.enc"
printf 'places data\n' >"$legacy_dir/places"
ln -s personal.el "$legacy_dir/personal-link.el"
mkdir -p \
  "$legacy_dir/elpa/lispm" \
  "$legacy_dir/elpa/lispm-0.21.2" \
  "$legacy_dir/elpa/lispm-ui" \
  "$legacy_dir/elpa/lispm-auth" \
  "$legacy_dir/elpa/lispm-kernel" \
  "$legacy_dir/elpa/lispm-finder" \
  "$legacy_dir/elpa/lispm-mail" \
  "$legacy_dir/elpa/lispm-remote" \
  "$legacy_dir/elpa/lispm-browser" \
  "$legacy_dir/elpa/magit-20260101"
printf 'old lispm\n' >"$legacy_dir/elpa/lispm/lispm.el"
printf 'mail pkg\n' >"$legacy_dir/elpa/lispm-mail/lispm-mail.el"
printf 'remote pkg\n' >"$legacy_dir/elpa/lispm-remote/lispm-remote.el"
printf 'browser pkg\n' >"$legacy_dir/elpa/lispm-browser/lispm-browser.el"
printf 'magit pkg\n' >"$legacy_dir/elpa/magit-20260101/magit.el"

# shellcheck disable=SC1091,SC2034
(
  . "$test_root/functions.sh"
  LISPM_HOME=$legacy_home
  SYS_DIR=$LISPM_HOME/sys
  USER_DIR=$LISPM_HOME/user
  prepare_user_dir
) >"$legacy_home/migrate.log" 2>&1

# User files migrated; tracked repo files not copied; absorbed elpa skipped;
# external elpa preserved; legacy directory untouched as backup.
[ "$(cat "$legacy_home/user/custom.el")" = '(setq custom-test t)' ]
[ "$(cat "$legacy_home/user/personal.el")" = '(setq personal-test t)' ]
[ "$(cat "$legacy_home/user/lispm/sessions/my chat.org")" = 'session history' ]
[ "$(cat "$legacy_home/user/lispm-auth/vault.enc")" = 'encrypted vault' ]
[ "$(cat "$legacy_home/user/places")" = 'places data' ]
[ -L "$legacy_home/user/personal-link.el" ]
[ ! -e "$legacy_home/user/lisp" ]
[ ! -e "$legacy_home/user/elpa/lispm" ]
[ ! -e "$legacy_home/user/elpa/lispm-0.21.2" ]
[ ! -e "$legacy_home/user/elpa/lispm-ui" ]
[ ! -e "$legacy_home/user/elpa/lispm-auth" ]
[ ! -e "$legacy_home/user/elpa/lispm-kernel" ]
[ ! -e "$legacy_home/user/elpa/lispm-finder" ]
[ -f "$legacy_home/user/elpa/lispm-mail/lispm-mail.el" ]
[ -f "$legacy_home/user/elpa/lispm-remote/lispm-remote.el" ]
[ -f "$legacy_home/user/elpa/lispm-browser/lispm-browser.el" ]
[ -f "$legacy_home/user/elpa/magit-20260101/magit.el" ]
[ -f "$legacy_home/user/.migrated-from-lispm-desktop" ]
grep -Fq '../sys/lispm/desktop/init.el' "$legacy_home/user/init.el"
grep -Fq '../sys/lispm/desktop/early-init.el' "$legacy_home/user/early-init.el"
# Legacy directory must remain completely intact as backup.
[ -f "$legacy_dir/custom.el" ]
[ -f "$legacy_dir/elpa/lispm/lispm.el" ]
printf 'PASS legacy lispm-desktop migrates cleanly to user/ with backup intact\n'

# Idempotency & user-customized init.el protection on second run.
printf '(setq custom-test '\''updated)\n' >"$legacy_home/user/custom.el"
printf ';;; user hand-edited init\n' >"$legacy_home/user/init.el"
# shellcheck disable=SC1091,SC2034
(
  . "$test_root/functions.sh"
  LISPM_HOME=$legacy_home
  SYS_DIR=$LISPM_HOME/sys
  USER_DIR=$LISPM_HOME/user
  prepare_user_dir
) >"$legacy_home/migrate-2.log" 2>&1
[ "$(cat "$legacy_home/user/custom.el")" = "(setq custom-test 'updated)" ]
[ "$(cat "$legacy_home/user/init.el")" = ';;; user hand-edited init' ]
printf 'PASS re-running prepare_user_dir is idempotent and preserves custom init.el\n'

# Safety guard: refuse non-absolute paths in migrate_legacy_user_dir.
# shellcheck disable=SC1091,SC2034
if (
  . "$test_root/functions.sh"
  LISPM_HOME=relative/path
  USER_DIR=relative/user
  migrate_legacy_user_dir
) >"$test_root/non-abs.log" 2>&1; then
  printf 'migrate_legacy_user_dir unexpectedly accepted relative paths\n' >&2
  exit 1
fi
grep -q 'refusing migration with non-absolute paths' "$test_root/non-abs.log"
printf 'PASS migrate_legacy_user_dir refuses non-absolute paths\n'
