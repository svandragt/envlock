#!/usr/bin/env bash
# Tests for the hooks of examples/ddev.envpool and examples/altis.envpool, with stub ddev and docker CLIs and a real git.
# shellcheck disable=SC2016  # check runs its command through bash -c, so $0 and $1 must stay unexpanded here.
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$here/lib.sh"
ln -s "$here/fakes/ddev" "$SCR/bin/ddev"
ln -s "$here/fakes/docker" "$SCR/bin/docker"
DDEV=$here/../examples/ddev.envpool
export FAKE_LOG=$SCR/fake.log FAKE_TABLES=$SCR/tables
mkdir "$FAKE_TABLES"

# hook POOL NAME ARGS...: runs one hook of the pool the way envlock runs a call with set -e off.
# shellcheck disable=SC1090  # the pool path is a variable.
hook() { ( set -uo pipefail; source "$1"; shift; "$@" ) 2>&1; }

# A repo with a linked worktree, like a leased one; info/exclude lives in the repo's own .git.
git init -q -b main "$SCR/main"
git -C "$SCR/main" -c commit.gpgsign=false -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$SCR/main" worktree add -q -b wt "$SCR/wt"
export ENVLOCK_ENV=my-project2 ENVLOCK_WORKTREE=$SCR/wt ENVLOCK_SLOT=1
EXCLUDE=$SCR/main/.git/info/exclude
COMPOSE=$SCR/wt/.ddev/docker-compose.envlock.yaml
LINE=/.ddev/docker-compose.envlock.yaml
mkdir -p "$SCR/wt/.ddev" "$SCR/main/.git/info"

echo "D1 envpool_mount writes the compose file, hides it from git and restarts the env"
: >"$FAKE_LOG"
OUT=$(hook "$DDEV" envpool_mount "$SCR/a" plugins/a "$SCR/with space" plugins/b); RC=$?
say "rc=$RC out=[$OUT]"
check "exits 0" [ "$RC" = 0 ]
check "the file has one volume line per pair" [ "$(cat "$COMPOSE")" = "services:
  web:
    volumes:
      - \"$SCR/a:/var/www/html/plugins/a\"
      - \"$SCR/with space:/var/www/html/plugins/b\"" ]
if python3 -c 'import yaml' 2>/dev/null; then
	check "the file parses as YAML with both volumes" python3 -c 'import sys, yaml; v = yaml.safe_load(open(sys.argv[1]))["services"]["web"]["volumes"]; sys.exit(v != [sys.argv[2] + "/a:/var/www/html/plugins/a", sys.argv[2] + "/with space:/var/www/html/plugins/b"])' "$COMPOSE" "$SCR"
else
	echo "  SKIP YAML parse: python3 has no yaml module"
fi
check "ddev restarted the env from the worktree" grep -qxF "$SCR/wt restart" "$FAKE_LOG"
check "the exclude line was added once" [ "$(grep -cxF "$LINE" "$EXCLUDE")" = 1 ]
check "git sees no change in the worktree" [ -z "$(git -C "$SCR/wt" status --porcelain)" ]

echo "D2 a second call keeps the exclude line once, even after a line without a final newline"
hook "$DDEV" envpool_mount "$SCR/a" plugins/a >/dev/null
check "still one exclude line" [ "$(grep -cxF "$LINE" "$EXCLUDE")" = 1 ]
printf '# mine' >"$EXCLUDE"
OUT=$(hook "$DDEV" envpool_mount "$SCR/a" plugins/a); RC=$?
say "rc=$RC exclude=[$(tr '\n' '|' <"$EXCLUDE")]"
check "exits 0" [ "$RC" = 0 ]
check "the line that had no newline is intact" grep -qxF '# mine' "$EXCLUDE"
check "the exclude line is on its own line" grep -qxF "$LINE" "$EXCLUDE"
hook "$DDEV" envpool_mount "$SCR/a" plugins/a >/dev/null
check "another call adds nothing" [ "$(grep -cxF "$LINE" "$EXCLUDE")" = 1 ]
: >"$EXCLUDE"
hook "$DDEV" envpool_mount "$SCR/a" plugins/a >/dev/null
check "an empty exclude file gets the line without a blank line before it" [ "$(cat "$EXCLUDE")" = "$LINE" ]

echo "D3 envpool_tidy removes the compose file and the override"
mkdir -p "$SCR/wt/.ddev/traefik/certs" "$SCR/wt/.ddev/traefik/config"
touch "$SCR/wt/.ddev/config.envlock.local.yaml" "$SCR/wt/.ddev/traefik/certs/my-project2.crt" "$SCR/wt/.ddev/traefik/config/my-project2.yaml"
hook "$DDEV" envpool_tidy my-project2 "$SCR/wt" >/dev/null
check "the compose file is gone" [ ! -e "$COMPOSE" ]
check "the override and the router files are gone" bash -c 'cd "$0/.ddev" && [ ! -e config.envlock.local.yaml ] && [ -z "$(find traefik -type f)" ]' "$SCR/wt"

tables() { printf '%s' "$2" >"$FAKE_TABLES/$1"; } # env, newline-separated table names
matches() { hook "$1" envpool_tables_match my-project2 >/dev/null; }
not() { ! "$@"; }
for pool in ddev altis; do
	p=$here/../examples/$pool.envpool
	echo "T-$pool envpool_tables_match needs every seed table in the env"
	tables my-project $'wp_a\nwp_b\n'; tables my-project2 $'wp_a\nwp_b\n'
	check "$pool: the same tables match" matches "$p"
	tables my-project2 $'wp_b\nwp_x\nwp_a\n'
	check "$pool: extra tables in the env still match" matches "$p"
	tables my-project2 $'wp_a\n'
	check "$pool: a missing seed table fails" not matches "$p"
	tables my-project2 ''
	check "$pool: an env with no tables fails" not matches "$p"
	tables my-project ''; tables my-project2 $'wp_a\n'
	check "$pool: an empty seed fails" not matches "$p"
	rm "$FAKE_TABLES/my-project"; tables my-project2 $'wp_a\n'
	check "$pool: a seed that cannot be read fails" not matches "$p"
done

summary
