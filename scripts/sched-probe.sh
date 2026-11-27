#!/usr/bin/env bash
#
# A side car for a bench, to see whether carriers wait for a CPU. Start it first, in its own shell, then
# run the bench as usual. It watches for each JVM of servlet.Main (one per run), and for each one:
#
#   scripts/sched-probe.sh schedstat <dir>   every 100 ms, reads /proc/<pid>/task/*/schedstat of the carrier threads
#   scripts/sched-probe.sh perf <dir>        perf sched record on all CPUs while the JVM lives, then perf sched latency
#
# Files, in <dir>, one set per JVM (n = 1, 2, ... in the order of the runs; 1 is the warm-up of the backend):
#
#   schedstat-<n>.csv    ms since the start, thread id, thread name, run_time ns, wait_time ns, timeslices
#   perf-<n>.data        perf sched record (big; delete it when done)
#   perf-<n>.latency     perf sched latency, sorted by max delay
#
# Stop it with Ctrl-C when the bench is over. Linux only. The sampler runs on SAMPLER_CPU (default 18,
# a spare CPU): set it to a CPU that no carrier core uses.

set -euo pipefail

MODE=${1:-}
DIR=${2:-}
[ "$(uname -s)" = Linux ] || { echo "sched-probe: Linux only" >&2; exit 1; }
case $MODE in schedstat | perf) ;; *) echo "Usage: scripts/sched-probe.sh schedstat|perf <dir>" >&2; exit 1 ;; esac
[ -n "$DIR" ] || { echo "Usage: scripts/sched-probe.sh schedstat|perf <dir>" >&2; exit 1; }
mkdir -p "$DIR"
SAMPLER_CPU=${SAMPLER_CPU:-18}
CARRIER_RE='^(mpsc-carrier-|ForkJoinPool-.*-worker-)'

# The pid of the server JVM of a run, empty if none.
find_pid() {
	pgrep -f 'examples\.servlet\.Main' | head -1 || true
}

n=0
echo "sched-probe $MODE: waiting for servlet.Main JVMs, files in $DIR"
while true; do
	pid=$(find_pid)
	if [ -z "$pid" ]; then
		sleep 0.2
		continue
	fi
	n=$((n + 1))
	echo "sched-probe: JVM $n, pid $pid"
	if [ "$MODE" = schedstat ]; then
		out="$DIR/schedstat-$n.csv"
		echo "ms,tid,thread,run_ns,wait_ns,timeslices" >"$out"
		start=$(date +%s%3N)
		# Wait a little: the carriers start with the first actor.
		while kill -0 "$pid" 2>/dev/null; do
			now=$(date +%s%3N)
			for t in /proc/"$pid"/task/*; do
				read -r comm <"$t/comm" 2>/dev/null || continue
				[[ $comm =~ $CARRIER_RE ]] || continue
				read -r r w c <"$t/schedstat" 2>/dev/null || continue
				echo "$((now - start)),${t##*/},$comm,$r,$w,$c"
			done >>"$out"
			sleep 0.1
		done
	else
		data="$DIR/perf-$n.data"
		# All CPUs, not only the JVM: a wake-up sent by a client or the kernel is not the JVM's event.
		# perf ends with its command, which ends with the JVM.
		sudo perf sched record -a -o "$data" -- tail --pid="$pid" -f /dev/null 2>"$DIR/perf-$n.log" || true
		sudo chown "$USER" "$data" 2>/dev/null || true
		perf sched latency -i "$data" --sort max >"$DIR/perf-$n.latency" 2>&1 || true
	fi
	echo "sched-probe: JVM $n done"
	# Do not catch the same JVM twice.
	while [ "$(find_pid)" = "$pid" ]; do sleep 0.2; done
done
