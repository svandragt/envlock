#!/usr/bin/env bash
# Tests for envlock mount and the envpool_mount hook.
# shellcheck disable=SC2016  # check runs its command through bash -c, so $0 and $1 must stay unexpanded here.
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$here/lib.sh"

ev() { cat "$LD/events.log" 2>/dev/null; }
evhas() { ev | grep -qE -- "$1"; }
nomount() { ! grep -q '^mount ' "$TEST_LOG"; }
mounts_of() { cat "$ED/$1.mounts" 2>/dev/null; }
last_mount() { grep '^mount ' "$TEST_LOG" | tail -1; }
# A repo with a lease held by pane p<N>, a source directory and a plugin directory in the worktree.
leased() { fresh "$1"; export TEST_MOUNT=1; mkdir -p "$T/src" "$T/src2" "$T/src3" "$T/repo/plug" "$T/repo/plug2"; touch "$T/repo/afile" "$T/afile"; acq "$T/repo"; }

echo "M1 without a lease mount exits 1 and runs no hook"
fresh m1; export TEST_MOUNT=1; mkdir -p "$T/src" "$T/repo/plug"
elrun repo mount "$T/src" plug
say "rc=$RC out=[$OUT]"
check "exits 1 and says to acquire first" bash -c '[ "$0" = 1 ] && grep -q "no lease" <<<"$1"' "$RC" "$OUT"
check "no hook ran and nothing was recorded" bash -c '[ ! -s "$0" ] && [ -z "$(ls "$1"/*.mounts 2>/dev/null)" ]' "$TEST_LOG" "$ED"

echo "M2 without envpool_mount mount exits 1"
fresh m2; mkdir -p "$T/src" "$T/repo/plug"
acq "$T/repo"
elrun repo mount "$T/src" plug
say "rc=$RC out=[$OUT]"
check "exits 1 and names the missing hook" bash -c '[ "$0" = 1 ] && grep -q "envpool_mount" <<<"$1"' "$RC" "$OUT"
check "nothing was recorded" [ ! -e "$ED/base.mounts" ]

echo "M3 bad arguments exit 1 and run no hook"
leased m3
bad() { elrun repo mount "$@"; say "mount $* -> rc=$RC out=[$OUT]"; [ "$RC" = 1 ] && [ -n "$OUT" ]; }
check "a dir that does not exist" bad "$T/nope" plug
check "a dir that is a file" bad "$T/afile" plug
check "an absolute path" bad "$T/src" /etc
check "a path with .." bad "$T/src" ../plug
check "a path with .. inside" bad "$T/src" plug/../plug
check "the worktree root" bad "$T/src" .
check "the worktree root written as ./" bad "$T/src" ./
check "a path that does not exist in the worktree" bad "$T/src" missing
check "a path that is a file" bad "$T/src" afile
# Each of these would break the .mounts record or the compose volume string, and every later mount re-sends all pairs.
for c in $'\t' $'\n' '$' '"' $'\\' ':'; do
	mkdir -p "$T/we${c}ird" "$T/repo/we${c}ird"
	check "a dir with ${c@Q}" bad "$T/we${c}ird" plug
	check "a path with ${c@Q}" bad "$T/src" "we${c}ird"
done
ln -s "$T/src2" "$T/repo/link"; mkdir "$T/repo/plug/in"; ln -s "$T/src2" "$T/repo/plug/in/out"
check "a path that is a symlink out of the worktree" bad "$T/src" link
check "a path with a symlink component out of the worktree" bad "$T/src" plug/in/out
check "no hook ran" nomount
check "nothing was recorded" [ ! -e "$ED/base.mounts" ]
check "the attach record is untouched" [ "$(attached_of base)" = "$T/repo" ]
elrun repo mount "$T/src"
check "a missing path is a usage error" bash -c '[ "$0" = 2 ] && grep -q "^usage:" <<<"$1"' "$RC" "$OUT"

echo "M4 mount runs the hook, records the pair and clears the attach record"
elrun repo mount "$T/src" plug
say "rc=$RC out=[$OUT] hook=[$(last_mount)] mounts=[$(mounts_of base)]"
check "exits 0" [ "$RC" = 0 ]
check "the hook saw env, worktree, slot and the pair" logged "mount base $T/repo 1 $T/src plug"
check "the record holds the dir and the path" [ "$(mounts_of base)" = "$T/src	plug" ]
check "the attach record is gone" [ -z "$(attached_of base)" ]
check "mounted is logged" evhas ' mounted base main pane '"$PANE"'$'
check "the lease is unchanged" held base

echo "M5 a second mount adds to the first, and the same path replaces its source"
elrun repo mount "$T/src2" plug2
check "the hook got both pairs" [ "$(last_mount)" = "mount base $T/repo 1 $T/src plug $T/src2 plug2" ]
elrun repo mount ../src3 plug
say "hook=[$(last_mount)] rc=$RC"
check "a relative dir became absolute and replaced the first source" [ "$(last_mount)" = "mount base $T/repo 1 $T/src3 plug $T/src2 plug2" ]
check "the record holds two lines" [ "$(mounts_of base | wc -l)" = 2 ]

echo "M6 status shows each mount"
elrun repo status
say "$OUT"
check "both mounts are listed" bash -c 'grep -qF "mount $0 -> plug" <<<"$2" && grep -qF "mount $1 -> plug2" <<<"$2"' "$T/src3" "$T/src2" "$OUT"
check "the source that was replaced is not listed" bash -c '! grep -qF "mount $0 -> plug" <<<"$1"' "$T/src" "$OUT"

echo "M7 a reuse keeps the mounts, the next new lease drops them and runs attach in full"
hp=$(holder_pid base); acq "$T/repo"
check "the reuse succeeded" [ "$RC:$OUT" = 0:base ]
check "the reuse kept the holder and the record" bash -c '[ "$(cat "$0/base.mounts" | wc -l)" = 2 ] && [ "$(sed "s/.* pid //" "$0/base.holder")" = "$1" ]' "$ED" "$hp"
: >"$TEST_LOG"
elrun repo release
wait_free base
acq "$T/repo"
say "OUT=[$OUT] rc=$RC log=[$(tr '\n' ';' <"$TEST_LOG")]"
check "the new lease took the env" [ "$OUT" = base ]
check "attach ran although the record had named this worktree" logged "attach base"
check "the record is gone" [ ! -e "$ED/base.mounts" ]
check "the attach record is back" [ "$(attached_of base)" = "$T/repo" ]
elrun repo status
check "status lists no mount" bash -c '! grep -q "mount " <<<"$0"' "$OUT"

echo "M8 a failing hook keeps the record, clears the attach record and exits with its status"
leased m8; export TEST_MOUNT_FAIL=3
elrun repo mount "$T/src" plug
say "rc=$RC out=[$OUT]"
check "exits 3" [ "$RC" = 3 ]
check "mount-failed carries the exit status" evhas ' mount-failed base main pane '"$PANE"' exit=3$'
check "no mounted line" bash -c '! grep -q " mounted " "$0/events.log"' "$LD"
check "the pair is recorded" [ "$(mounts_of base)" = "$T/src	plug" ]
check "the attach record is gone" [ -z "$(attached_of base)" ]
check "the lease is unchanged" held base

echo "M9 destroying a grown env deletes its mounts"
fresh m9; export TEST_ENVS=base TEST_MAX=3 TEST_PREFIX=g TEST_DESTROY=1 TEST_MOUNT=1
elrun repo grow
printf '/x\ty\n' >"$ED/g2.mounts"
elrun repo shrink
say "shrink: rc=$RC out=[$OUT]"
check "g2 was removed and its mounts are gone" bash -c 'grep -q "removed g2" <<<"$0" && [ ! -e "$1/g2.mounts" ]' "$OUT" "$ED"

echo "M10 a dir with a space mounts and round-trips through the record and status"
leased m10; mkdir "$T/with space"
elrun repo mount "$T/with space" plug
say "rc=$RC hook=[$(last_mount)] mounts=[$(mounts_of base)]"
check "exits 0" [ "$RC" = 0 ]
check "the hook got the dir as one argument" bash -c 'grep "^mountargs " "$0" | tail -1 | grep -qxF "mountargs [$1] [plug]"' "$TEST_LOG" "$T/with space"
check "the record holds the dir intact" [ "$(mounts_of base)" = "$T/with space	plug" ]
elrun repo status
check "status lists the dir intact" bash -c 'grep -qxF "  mount $0 -> plug" <<<"$1"' "$T/with space" "$OUT"

summary
