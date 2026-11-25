#!/usr/bin/env bash
# Tests for T3 Code as the agent host: the lease follows the thread's status in `t3 thread show --json`.
# shellcheck disable=SC2016  # check runs its command through bash -c, so $0 and $1 must stay unexpanded here.
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$here/lib.sh"
export ENVLOCK_POLL=0.2

ev() { cat "$LD/events.log" 2>/dev/null; }
evhas() { ev | grep -qE -- "$1"; }
# acq_t3 THREAD [args]: acquire from a T3 thread, outside any herdr pane.
acq_t3() { local th=$1; shift; OUT=$(cd "$T/repo" && env -u HERDR_PANE_ID T3CODE_THREAD_ID="$th" T3CODE_CLI_PATH="$SCR/bin/t3" "$EL" acquire "$@" 2>"$T/err"); RC=$?; ERR=$(cat "$T/err"); }
status_of() { echo "$2" >"$STUB_DIR/t3-$1"; }
# Waits until the holder has polled the stub at least once.
polled() { local _; for _ in $(seq 40); do grep -q "thread show $1 --json" "$STUB_DIR/t3-calls" 2>/dev/null && return 0; sleep 0.1; done; return 1; }

echo "T1 a T3 thread takes a lease that stays while its run is active"
fresh t1
acq_t3 import:claudeAgent:th1
say "rc=$RC out=[$OUT] err=[$ERR]"
check "acquire succeeds and prints the env" bash -c '[ "$0" = 0 ] && [ "$1" = base ]' "$RC" "$OUT"
check "the holder file names the thread" grep -q ' pane import:claudeAgent:th1 pid ' "$ED/base.holder"
check "the holder polls t3 thread show" polled import:claudeAgent:th1
check "base held while running" held base
for s in starting running waiting preparing queued; do
	status_of import:claudeAgent:th1 "$s"; sleep 1.5
	check "base still held while $s" held base
done

echo "T2 the lease ends when the run completes"
status_of import:claudeAgent:th1 completed
check "base freed" wait_free base
sleep 0.3
check "released line says idle or done" evhas ' released base main pane import:claudeAgent:th1 \(idle or done\)$'

for s in idle interrupted failed cancelled; do
	echo "T3 the lease ends when the thread is $s"
	fresh "t3-$s"
	status_of th "$s"
	acq_t3 th
	check "acquire succeeded" [ "$RC" = 0 ]
	check "base freed" wait_free base
done

echo "T4 a thread that is gone ends the lease as a failed wait"
fresh t4
acq_t3 th
polled th
touch "$STUB_DIR/t3-th.gone"
check "base freed" wait_free base
sleep 0.3
check "released line says the wait failed with exit 1" evhas ' released base main pane th \(wait failed, exit=1\)$'

echo "T5 release ends a T3 lease and its poll"
fresh t5
acq_t3 th
polled th
OUT=$(cd "$T/repo" && "$EL" release 2>&1); RC=$?
check "release succeeded" bash -c '[ "$0" = 0 ] && grep -q "released base" <<<"$1"' "$RC" "$OUT"
check "base freed" wait_free base
check "no poll process left" bash -c '! pgrep -f "^([^ ]*/)?python[0-9.]* $SCR/bin/envlock __t3wait .* th$" >/dev/null'

echo "T6 T3CODE_CLI_PATH that is not the t3 CLI"
fresh t6
OUT=$(cd "$T/repo" && env -u HERDR_PANE_ID T3CODE_THREAD_ID=th T3CODE_CLI_PATH="$T/nope" "$EL" acquire 2>&1); RC=$?
say "rc=$RC out=[$OUT]"
check "exits 1 with a message naming T3CODE_CLI_PATH" bash -c '[ "$0" = 1 ] && grep -q "T3CODE_CLI_PATH" <<<"$1"' "$RC" "$OUT"
check "nothing leased, no hooks ran" bash -c '[ ! -s "$0" ]' "$TEST_LOG"

echo "T6b T3CODE_CLI_PATH that names a directory"
fresh t6b
OUT=$(cd "$T/repo" && env -u HERDR_PANE_ID T3CODE_THREAD_ID=th T3CODE_CLI_PATH="$T" "$EL" acquire 2>&1); RC=$?
say "rc=$RC out=[$OUT]"
check "exits 1 with a message naming T3CODE_CLI_PATH" bash -c '[ "$0" = 1 ] && grep -q "T3CODE_CLI_PATH" <<<"$1"' "$RC" "$OUT"
OUT=$(cd "$T/repo" && env -u HERDR_PANE_ID -u T3CODE_CLI_PATH T3CODE_THREAD_ID=th "$EL" acquire 2>&1); RC=$?
check "an unset T3CODE_CLI_PATH says it is not set" bash -c '[ "$0" = 1 ] && grep -q "T3CODE_CLI_PATH is not set" <<<"$1"' "$RC" "$OUT"

echo "T8 two failed polls in a row keep the lease; the next good poll decides"
fresh t8
acq_t3 th
polled th
echo 2 >"$STUB_DIR/t3-th.flaky"
sleep 1
check "base still held after two failed polls" held base
status_of th completed
check "base freed once the run completes" wait_free base
sleep 0.3
check "released line says idle or done" evhas ' released base main pane th \(idle or done\)$'

echo "T9 a t3 call that hangs counts as a failed poll"
fresh t9
acq_t3 th
polled th
touch "$STUB_DIR/t3-th.hang"
check "base freed after three timed-out polls" bash -c 'for _ in $(seq 60); do flock -n "$0" true 2>/dev/null && exit 0; sleep 0.1; done; exit 1' "$ED/base.lock"
check "the hung call got TERM first, so the wrapper's traps run" [ -e "$STUB_DIR/t3-th.termed" ]
check "no hung t3 call left" bash -c '! kill -0 "$(cat "$0")" 2>/dev/null' "$STUB_DIR/t3-th.hangpid"

echo "T9b a hung call that ignores TERM and leaves a child on stdout still counts as a failed poll"
fresh t9b
acq_t3 th
polled th
touch "$STUB_DIR/t3-th.stubborn"
sleep 2.5
check "base still held after the first stubborn call" held base
check "base freed after three failed polls" bash -c 'for _ in $(seq 300); do flock -n "$0" true 2>/dev/null && exit 0; sleep 0.1; done; exit 1' "$ED/base.lock"
# The children inherit the ignored TERM, so only KILL ends them.
xargs -r kill -KILL <"$STUB_DIR/t3-th.childpid" 2>/dev/null

echo "T9c a t3 CLI that cannot start counts as a failed poll"
fresh t9c
mkdir -p "$T/cli"; cp "$SCR/bin/t3" "$T/cli/t3"
# A slower poll for this case: failed starts return at once, so the check needs a whole poll of margin before the third one.
OUT=$(cd "$T/repo" && env -u HERDR_PANE_ID ENVLOCK_POLL=1 T3CODE_THREAD_ID=th T3CODE_CLI_PATH="$T/cli/t3" "$EL" acquire 2>/dev/null); RC=$?
polled th
chmod -x "$T/cli/t3"
sleep 1.2
check "base still held after one or two failed starts" held base
check "base freed after three failed starts" wait_free base
sleep 0.3
check "released line says exit=126" evhas ' released base main pane th \(wait failed, exit=126\)$'

echo "T10 a status envlock does not know keeps the lease"
fresh t10
status_of th mystery
acq_t3 th
polled th
sleep 1
check "base still held" held base
status_of th completed
check "base freed once the run completes" wait_free base

echo "T11 a t3 call killed by a signal logs 128 plus the signal"
fresh t11
touch "$STUB_DIR/t3-th.kill"
acq_t3 th
check "base freed" wait_free base
sleep 0.3
check "released line says exit=137" evhas ' released base main pane th \(wait failed, exit=137\)$'

echo "T7 T3CODE_THREAD_ID wins over HERDR_PANE_ID, which a T3 app started from a herdr pane inherits"
fresh t7
OUT=$(cd "$T/repo" && HERDR_PANE_ID=p1 T3CODE_THREAD_ID=th T3CODE_CLI_PATH="$SCR/bin/t3" "$EL" acquire 2>/dev/null); RC=$?
check "acquire succeeded" [ "$RC" = 0 ]
check "the holder file names the thread" grep -q ' pane th pid ' "$ED/base.holder"
check "the holder polls t3" polled th
check "no herdr wait runs" nowait p1
status_of th completed; wait_free base

summary
