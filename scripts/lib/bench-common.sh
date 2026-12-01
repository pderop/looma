# The code that bench-user.sh and bench-servlet.sh share. Sourced by them; not meant to be run
# on its own.
#
# A benchmark script sets BENCH, WARMUP and HEAP_NOTE, and defines:
#   usage                       its --help; common_usage prints the shared part
#   bench_flag <opt>            its options without a value; returns 1 for an unknown one
#   bench_option <opt> <value>  its options with a value; returns 1 for an unknown one
#   bench_args <scheduler> <depth> <mode>
#                               sets main, the class of a run, and adds to args, its JVM options
# and sets BACKEND_MAIN and BACKEND_ARGS before start_backend. Then it calls parse_options "$@"
# and setup, and runs its runs with run.

die() {
	echo "$(basename "$0"): $*" >&2
	exit 1
}

# declare -gA and empty arrays under set -u need bash 4.4. macOS ships bash 3.2: brew install bash.
((BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4))) ||
	die "needs bash 4.4 or newer, this is $BASH_VERSION (on macOS: brew install bash)"

# waits_of and WAIT_LIMIT, shared with scripts/charts.sh.
. "$(dirname "${BASH_SOURCE[0]}")/summary.sh"

common_usage() {
	cat <<'USAGE'
Each run is one JVM, with one scheduler. Each scheduler gets --rounds rounds. A round:

  r<n>           a measure at --rate: a warm-up, then 20 seconds measured
  c2c, stat      round 1 only: the same, with perf c2c, then with perf stat (on Linux, the script
                 needs perf)
  r<n>-ramp      after the warm-up, the rate starts at --rate and goes up by --step at each step,
                 each step 10 seconds measured, until a step is not kept up with

In a round, each of these goes through every scheduler before the next one starts.

Part of a campaign (combine them; --rounds 1 for a shorter one):

  --step 0 --no-perf                only the measure at --rate: no ramp, no perf or epsilon run
  --step 0                          only the measure at --rate and the perf runs: no ramp
  --ramps-only                      only the ramps: no measure at --rate, so no perf or epsilon run
  --schedulers <list>               only these schedulers

A ramps-only run has no measure: publishing it replaces the measures of that benchmark.

All runs use the same jar and the same JVM flags: only the scheduler changes.

The default CPUs are those of an AMD Ryzen 9 9950X. On another machine, give the four lists,
with commas and ranges only (3-12), and no CPU in two lists:

  --cpus-carriers <list>   One carrier per CPU, one CPU per core. Default: 3-12.
  --cpus-spare <list>      CPUs the server does not use: the probe of the waits runs there. The server JVM
                           (carriers, GC, JIT) is pinned to the carrier CPUs only. None on a core of a
                           carrier. Default: 2,18 (the two CPUs of one core). Empty: the probe is not pinned.
  --cpus-client <list>     The load generator: one connection thread per CPU. Default: 0,1,16,17.
  --cpus-backend <list>    The backend. Default: 13,14,15,29,30,31.
  --reactors <n>           The backend's reactor threads, on those CPUs. Default: one per CPU.
  --connections <n>        The size of a pool of backend connections: one pool per group of the
                           user benchmark, one per container of the servlet benchmark. Default: 8.
  --rate <n>               Requests per second in all. Default: 150000.
  --step <n>               The ramp: requests per second added at each step, 0 for no ramp.
                           Default: 20000.
  --max-rate <n>           The ramp stops after this rate, 0 for no limit. Default: 0.
  --rounds <n>             Rounds per scheduler: r1 and r1-ramp, r2 and r2-ramp... Default: 2.
  --no-perf                No c2c, stat, walk or epsilon run: only the measures and the ramps.
  --ramps-only             Only the ramps: no measure at --rate, so no c2c, stat, walk or epsilon
                           run either. The summary then has only the max req/s.
  --hot-carrier <pct>      A skewed load: the actors placed on carrier 0 (groups of
                           the user benchmark, containers of the servlet one) get pct % of the
                           requests, 1 to 99; the other actors share the rest. Default: 0, the same share
                           for each. The campaign is then <bench>-skewed-<date>-<time>, published
                           apart from the others.
  --perf-sched             To find out why carriers waited for a CPU (Carrier waits in the summary): every
                           measure and every ramp also records perf sched on all the CPUs, whatever the other
                           runs do. Its report of the delays and the waits of the carriers go to runs/. perf
                           slows the run down, with a p99 several times higher: the run is not a
                           measurement. Meant for one run: --schedulers <one> --rounds 1, and --ramps-only or --step 0.
  --schedulers <list>      The schedulers to run, comma-separated: mpsc, jdk. Default: both.
  --out <dir>              Default: bench/<bench>-<date>-<time>, in the project.
  --summary-only           Runs nothing: writes again the tables of <out>/summary.md, from the
                           files of its runs. Give --out and the options of the campaign; the
                           schedulers and the number of measures and of ramps come from the
                           files.

USAGE
}

CARRIER_LIST=3-12
SPARE_LIST=2,18
CLIENT_LIST=0,1,16,17
BACKEND_LIST=13,14,15,29,30,31
RATE=150000
STEP=20000
MAX_RATE=0
PERF=1
RAMPS_ONLY=0
ROUNDS=2
OUT=
SUMMARY_ONLY=0
MEASURE=20
STEP_SECONDS=10
# A ramp also gives the last step with a p99 under this, in µs: a rate with an acceptable latency.
P99_LIMIT=1000
SETTLE_SECONDS=3
CONNECTIONS=8
BACKEND_THREADS=
HOT_CARRIER=0
PERF_SCHED=0
# All the schedulers, in the order of the tables. All run by default.
KNOWN_SCHEDULERS="mpsc jdk"
SCHEDULERS=$KNOWN_SCHEDULERS
SCHEDULERS_GIVEN=0

# parse_options "$@": the shared options, then those of the benchmark, through bench_flag and
# bench_option.
parse_options() {
	COMMAND_LINE="$0${*:+ $*}"
	while [ $# -gt 0 ]; do
		case $1 in
			-h | --help) usage; exit 0 ;;
			--no-perf) PERF=0; shift; continue ;;
			--perf-sched) PERF_SCHED=1; shift; continue ;;
			--ramps-only) RAMPS_ONLY=1 PERF=0; shift; continue ;;
			--summary-only) SUMMARY_ONLY=1; shift; continue ;;
		esac
		! bench_flag "$1" || { shift; continue; }
		[ $# -ge 2 ] || die "$1: unknown option, or it needs a value (try --help)"
		case $1 in
			--cpus-carriers) CARRIER_LIST=$2 ;;
			--cpus-spare) SPARE_LIST=$2 ;;
			--cpus-client) CLIENT_LIST=$2 ;;
			--cpus-backend) BACKEND_LIST=$2 ;;
			--reactors) BACKEND_THREADS=$2 ;;
			--rate) RATE=$2 ;;
			--step) STEP=$2 ;;
			--max-rate) MAX_RATE=$2 ;;
			--rounds) ROUNDS=$2 ;;
			--schedulers) SCHEDULERS=${2//,/ }; SCHEDULERS_GIVEN=1 ;;
			--out) OUT=$2 ;;
			--connections) CONNECTIONS=$2 ;;
			--hot-carrier) HOT_CARRIER=$2 ;;
			*) bench_option "$1" "$2" || die "unknown option '$1' (try --help)" ;;
		esac
		shift 2
	done

	[ -n "${SCHEDULERS// /}" ] || die "--schedulers is empty"
	for s in $SCHEDULERS; do
		[[ " $KNOWN_SCHEDULERS " == *" $s "* ]] || die "unknown scheduler '$s' (try --help)"
	done
	for n in "$RATE" "$STEP" "$MAX_RATE" "$ROUNDS" "$CONNECTIONS" "$HOT_CARRIER"; do
		[[ $n =~ ^[0-9]+$ ]] || die "not a number: '$n'"
	done
	[[ -z $BACKEND_THREADS || $BACKEND_THREADS =~ ^[1-9][0-9]*$ ]] || die "--reactors needs a number above 0, not '$BACKEND_THREADS'"
	((RATE > 0 && ROUNDS > 0 && CONNECTIONS > 0)) || die "--rate, --rounds and --connections must be above 0"
	HOT_CARRIER=$((10#$HOT_CARRIER))
	((HOT_CARRIER < 100)) || die "--hot-carrier must be between 0 (none) and 99"
	# A round is one measure and one ramp: as many of each. --ramps-only: no measure.
	REPS=$ROUNDS RAMP_RUNS=$ROUNDS
	if [ "$RAMPS_ONLY" = 1 ]; then
		((STEP > 0)) || die "--ramps-only needs a ramp: not with --step 0"
		REPS=0
	fi
}

# "2-7,10" -> one CPU per line.
expand_cpus() {
	local part IFS=,
	for part in $1; do
		case $part in
			*-*) seq "${part%-*}" "${part#*-}" ;;
			*) echo "$part" ;;
		esac
	done
}

# setup: checks the CPU lists, prepares the machine, finds the JDK, makes the output directory
# $OUT and its runs/ directory $RUNS.
setup() {
	# The three CPU lists: commas and ranges only, and no CPU in two lists.
	declare -gA LIST_OF=()
	local opt name list part cpus cpu topo core s
	for opt in carriers:$CARRIER_LIST spare:$SPARE_LIST client:$CLIENT_LIST backend:$BACKEND_LIST; do
		name=${opt%%:*} list=${opt#*:}
		[ "$name" != spare ] || [ -n "$list" ] || continue
		[[ $list =~ ^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$ ]] ||
			die "--cpus-$name '$list': give CPUs with commas and ranges only, as in 3-12"
		for part in ${list//,/ }; do
			[[ $part != *-* ]] || ((${part%-*} <= ${part#*-})) || die "--cpus-$name '$list': the range $part goes down"
		done
		cpus=$(expand_cpus "$list")
		for cpu in $cpus; do
			[ -z "${LIST_OF[$cpu]:-}" ] || die "CPU $cpu is twice in the lists: --cpus-${LIST_OF[$cpu]} and --cpus-$name"
			LIST_OF[$cpu]=$name
		done
	done
	[ -n "$BACKEND_THREADS" ] || BACKEND_THREADS=$(expand_cpus "$BACKEND_LIST" | wc -l | tr -d ' ')

	ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
	cd "$ROOT"
	# Turbo off, a fixed frequency, perf allowed. Applying it again keeps the saved originals.
	[ "$(uname -s)" != Linux ] || scripts/lib/linux-setup.sh >/dev/null ||
		die "scripts/lib/linux-setup.sh failed: run it by hand to see why"
	source scripts/lib/loom-jdk.sh
	JAVA=$LOOM_JAVA
	CP=${CP:-$(scripts/lib/classpath.sh)}
	CARRIER_CPUS=($(expand_cpus "$CARRIER_LIST"))
	((HOT_CARRIER == 0 || ${#CARRIER_CPUS[@]} >= 2)) || die "--hot-carrier needs at least 2 carriers"
	((HOT_CARRIER == 0 || HOT_CARRIER * ${#CARRIER_CPUS[@]} > 100)) ||
		die "--hot-carrier must be more than the even share of a carrier: $((100 / ${#CARRIER_CPUS[@]}))%"

	# Two carriers on the two CPUs of one core would share its L2. A spare CPU on the core of a carrier
	# would disturb it. Two spare CPUs may share a core: no carrier uses it.
	declare -gA CORE_OF=()
	SPARE_CPUS=()
	[ -z "$SPARE_LIST" ] || SPARE_CPUS=($(expand_cpus "$SPARE_LIST"))
	for cpu in "${CARRIER_CPUS[@]}" ${SPARE_CPUS[@]+"${SPARE_CPUS[@]}"}; do
		topo=/sys/devices/system/cpu/cpu$cpu/topology
		[ -r "$topo/core_id" ] || continue
		core=$(cat "$topo/physical_package_id"):$(cat "$topo/core_id")
		[ -z "${CORE_OF[$core]:-}" ] || die "CPUs ${CORE_OF[$core]} and $cpu of the server share a core"
		[ "${LIST_OF[$cpu]}" != carriers ] || CORE_OF[$core]=$cpu
	done
	# The checks of the benchmark, if it has some: before the output folder exists.
	! declare -F bench_checks >/dev/null || bench_checks

	OUT=${OUT:-$ROOT/bench/$BENCH$( ((HOT_CARRIER == 0)) || echo -skewed)-$(date +%Y%m%d-%H%M%S)}
	[ ! -e "$OUT" ] || die "$OUT already exists"
	RUNS=$OUT/runs
	mkdir -p "$RUNS"

	if command -v taskset >/dev/null; then
		PIN=(taskset -c "$CARRIER_LIST")
		BACKEND_PIN=(taskset -c "$BACKEND_LIST")
	else
		echo "no taskset: nothing is pinned, a smoke test and not a measurement" >&2
		PIN=()
		BACKEND_PIN=()
	fi
	C2C=0
	if [ "$PERF" = 1 ]; then
		command -v perf >/dev/null && C2C=1
		# On Linux, the c2c, stat and walk runs are part of every measurement: no perf, no run.
		[ "$C2C" = 1 ] || [ "$(uname -s)" != Linux ] || die "perf is needed on Linux (the c2c, stat and walk runs), or --no-perf"
		# Elsewhere, there is no perf: a smoke test, without the c2c, stat and walk runs.
		[ "$C2C" = 1 ] || echo "no perf: no c2c, stat or walk run, a smoke test and not a measurement" >&2
	fi
	[ "$PERF_SCHED" = 0 ] || { [ "$(uname -s)" = Linux ] && command -v perf >/dev/null; } || die "--perf-sched needs Linux and perf"

	# Whatever this script started -- the backend, a benchmark JVM, perf -- dies with it.
	trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
	trap 'exit 130' INT TERM

	CLK=$(getconf CLK_TCK 2>/dev/null || echo 100)
	S=$(wc -w <<<"$SCHEDULERS")
}

turbo() {
	local f
	for f in /sys/devices/system/cpu/intel_pstate/no_turbo /sys/devices/system/cpu/cpufreq/boost; do
		[ -r "$f" ] || continue
		case $f:$(cat "$f") in */no_turbo:1 | */boost:0) echo off ;; *) echo ON ;; esac
		return
	done
	echo unknown
}

# ITMT, the "preferred cores" of the kernel: it may put two busy threads on one CPU. On AMD it is
# amd_pstate's prefcore, on Intel sched_itmt_enabled.
itmt() {
	local f=/sys/devices/system/cpu/amd_pstate/prefcore
	if [ -r "$f" ]; then
		case $(cat "$f") in enabled) echo "yes (amd_pstate prefcore: enabled)" ;; *) echo "no (amd_pstate prefcore: $(cat "$f"))" ;; esac
	elif [ -r /proc/sys/kernel/sched_itmt_enabled ]; then
		case $(cat /proc/sys/kernel/sched_itmt_enabled) in 1) echo "yes (sched_itmt_enabled: 1)" ;; *) echo "no (sched_itmt_enabled: 0)" ;; esac
	else
		echo "unknown: no amd_pstate prefcore, no sched_itmt_enabled"
	fi
}

# header <title>: the title and the machine, at the top of a summary. With --hot-carrier, the title
# says the load is skewed: publish.sh reads it.
header() {
	echo "# $1$( ((HOT_CARRIER == 0)) || echo ", skewed load")"
	echo
	echo '```'
	printf 'date         %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
	printf 'host         %s, %s %s\n' "$(hostname)" "$(uname -s)" "$(uname -r)"
	printf 'cpu model    %s\n' "$(lscpu 2>/dev/null | sed -n 's/^Model name:[[:space:]]*//p' | head -1)"
	printf 'turbo        %s\n' "$(turbo)"
	printf 'itmt on      %s\n' "$(itmt)"
	printf 'java         %s\n' "$("$JAVA" -version 2>&1 | sed -n 2p)"
	printf 'server       CPUs %s, %s backend connections per pool\n' "$CARRIER_LIST" "$CONNECTIONS"
	printf 'spare        CPUs %s (the probe)\n' "${SPARE_LIST:-none}"
	printf 'clients      CPUs %s\n' "$CLIENT_LIST"
	printf 'backend      CPUs %s, %s reactors\n' "$BACKEND_LIST" "$BACKEND_THREADS"
	# The epsilon runs, user benchmark only, are part of the perf runs.
	printf 'heap         %s%s\n' "$HEAP_NOTE" "$([ "$BENCH" = user ] && [ "$PERF" = 1 ] && echo "; the epsilon runs 12g, Epsilon")"
	printf 'command      %s\n' "$COMMAND_LINE"
	echo '```'
}

# start_backend: the backend of the benchmark, $BACKEND_MAIN with $BACKEND_ARGS, in a process of its
# own, for all its runs, on port 8081. Its console is $OUT/backend.out.
start_backend() {
	local out=$OUT/backend.out
	(exec 3<>/dev/tcp/127.0.0.1/8081) 2>/dev/null && die "port 8081 is in use: is another backend running?"
	${BACKEND_PIN[@]+"${BACKEND_PIN[@]}"} "$JAVA" "${BACKEND_ARGS[@]}" -cp "$CP" "$BACKEND_MAIN" >"$out" 2>&1 &
	BACKEND_PID=$!
	for _ in $(seq 100); do
		grep -qs 'listening' "$out" && return 0
		kill -0 "$BACKEND_PID" 2>/dev/null || die "the backend did not start: $(cat "$out")"
		sleep 0.2
	done
	die "the backend never said it was listening: see $out"
}

stop_backend() {
	kill "$BACKEND_PID" 2>/dev/null || true
	wait "$BACKEND_PID" 2>/dev/null || true
}

# follow <pid> <file>: prints the lines of <file> as they come, until the process <pid> exits.
# The same on Linux and macOS, where tail has no --pid.
follow() {
	local pid=$1 line part=
	# The process creates the file: it may not be there yet.
	until [ -e "$2" ]; do
		kill -0 "$pid" 2>/dev/null || return 0
		sleep 0.1
	done
	{
		while kill -0 "$pid" 2>/dev/null; do
			if IFS= read -r line; then
				printf '%s\n' "$part$line"
				part=
			else
				# The end of the file for now: keep a line not yet finished, and look again.
				part+=$line
				sleep 0.2
			fi
		done
		# The process is gone: what it wrote last.
		while IFS= read -r line || [ -n "$line" ]; do
			printf '%s\n' "$part$line"
			part=
		done
	} <"$2"
}

# show_steps <pid> <out> <name>: as a ramp goes, one line per step, once its report is out, and the
# last rate kept up with.
show_steps() {
	follow "$1" "$2" | awk -v name="$3" '
		/^step /                { rate = $2; late = 0 }
		/did not keep up|no backend response/ { late = 1 }
		/^$/ && rate != ""      { printf "  %s  %s req/s: %s\n", name, rate, late ? "did not keep up" : "kept up"; rate = ""; fflush() }
		/^retry /               { sub(/:$/, "", $6); printf "  %s  %s req/s: retry %s of %s\n", name, $2, $4, $6; fflush() }
		/^ramp +kept up with /  { sub(/^ramp +/, ""); printf "  %s  %s\n", name, $0; fflush() }' || true
}

# wait_line <pid> <out> <word>: waits for the line of the console <out> that starts with <word>.
# Main writes "window" just before the warm-up, and "measure" when the measure starts. Gives up
# when the JVM <pid> exits first.
wait_line() {
	local pid=$1 out=$2 word=$3
	until grep -qs "^$word " "$out"; do
		kill -0 "$pid" 2>/dev/null || return 1
		sleep 0.1
	done
}

# perf c2c over the measure, minus 3 seconds at each end. Its report waits for the JVM to exit,
# which writes the map of the JIT-compiled code.
c2c() {
	local s=$1 pid=$2 out=$3
	wait_line "$pid" "$out" measure || return 0
	sleep 3
	perf c2c record -F 1000 -p "$pid" -o "$RUNS/$CASE-c2c-$s.data" -- sleep $((MEASURE - 6)) \
		>"$RUNS/$CASE-c2c-$s.record.log" 2>&1 || true
	while kill -0 "$pid" 2>/dev/null; do sleep 1; done
	DEBUGINFOD_URLS= perf c2c report -i "$RUNS/$CASE-c2c-$s.data" --stdio --full-symbols \
		>"$OUT/$CASE-c2c-$s.txt" 2>&1 || true
}

# perf stat over the measure, minus 3 seconds at each end, per thread.
stat() {
	local s=$1 pid=$2 out=$3
	wait_line "$pid" "$out" measure || return 0
	sleep 3
	perf stat --per-thread -x, -p "$pid" -e cycles -e instructions -- sleep $((MEASURE - 6)) \
		2>"$RUNS/$CASE-stat-$s.counts" || true
	{
		echo "# perf stat --per-thread -x, -e cycles -e instructions: the counts of each thread of the JVM,"
		echo "# during the measure, minus 3 s at each end. One line per thread and counter. The fields:"
		echo "#   1. the thread: its name, then its id"
		echo "#   2. the count: a number, of cycles or of instructions as field 4 says"
		echo "#   3. the unit: empty"
		echo "#   4. the name of the counter: the word cycles or the word instructions"
		echo "#   5. how long the thread was counted, in ns"
		echo "#   6. the share of that time the counter really ran, in %"
		echo "#   7. and 8. a metric and its unit: empty here"
		echo "# <not counted>: the thread did not run during the window."
		echo "# summary.md: instructions is the sum of field 2 on the lines where field 4 is instructions,"
		echo "# for every thread but client-* (the load); cycles is the same on the lines where it is cycles."
		cat "$RUNS/$CASE-stat-$s.counts"
	} >"$RUNS/$CASE-stat-$s.csv"
	rm -f "$RUNS/$CASE-stat-$s.counts"
}

# The wait of the carriers for a CPU, over a whole run. Every 100 ms, it reads for each carrier thread of
# the JVM <pid> the file /proc/<pid>/task/<tid>/schedstat: its second field is the time the thread has
# waited for a CPU while ready to run, since it started, in ns. The carriers are the threads of the MPSC
# scheduler (mpsc-carrier-<n>) and those of the JDK's ForkJoinPool (ForkJoinPool-<n>-worker-<m>). The
# JVM shortens a long thread name in /proc to 15 characters: those are called ForkJoi..rker-<m>. The
# workers of the common pool have that name too: they are counted, and wait for nothing.
# Its first field is the time the thread has run on a CPU, in ns: it shows how busy each carrier is.
# One line per carrier and sample, in <file>: the ms of the clock of the machine, the thread as
# <name>/<tid>, wait_ns, run_ns.
# Reading one small file per carrier ten times a second costs little. It is pinned to the spare CPUs, which
# the server does not use. Linux only.
schedstat_probe() {
	local pid=$1 file=$2 t comm r w c up
	[ -d "/proc/$pid/task" ] || return 0
	[ -z "$SPARE_LIST" ] || ! command -v taskset >/dev/null || taskset -cp "$SPARE_LIST" "$BASHPID" >/dev/null 2>&1 || true
	echo "ms,thread,wait_ns,run_ns" >"$file"
	while kill -0 "$pid" 2>/dev/null; do
		read -r up _ </proc/uptime || break
		for t in /proc/"$pid"/task/*; do
			{ read -r comm <"$t/comm"; } 2>/dev/null || continue
			[[ $comm == mpsc-carrier-* || $comm == ForkJoi..rker-* ]] || continue
			{ read -r r w c <"$t/schedstat"; } 2>/dev/null || continue
			echo "$((10#${up/./} * 10)),$comm/${t##*/},$w,$r"
		done >>"$file"
		sleep 0.1
	done
}

# perf sched record on all the CPUs, while the JVM <pid> lives, for the post-mortem of a wait
# (--perf-sched). All the CPUs, not only the JVM: a wake-up sent by a client or by the kernel is not an event of
# the JVM, and perf sched needs it to measure a delay. It writes, in runs/<name>.perf-sched.*:
#   data      the recording, big (several GB): kept, to look at it again with perf sched; never published
#   latency   perf sched latency: for each thread, its delays between being woken and running, the worst first
#   waits     perf sched timehist, only the carriers, only the times they waited more than 1 ms for a CPU
perf_sched_record() {
	local pid=$1 name=$2 base=$RUNS/$2.perf-sched
	sudo perf sched record -a -o "$base.data" -- tail --pid="$pid" -f /dev/null >"$base.log" 2>&1 || return 0
	sudo chown "$(id -u):$(id -g)" "$base.data" 2>/dev/null || true
	perf sched latency -i "$base.data" --sort max >"$base.latency" 2>&1 || true
	{
		echo "# perf sched timehist, the carriers that waited more than 1 ms for a CPU. The columns:"
		echo "#   time (s, the clock of perf), [cpu], task name[tid/pid], wait time: asleep (ms),"
		echo "#   sch delay: ready to run, waiting for a CPU (ms), run time (ms)"
		perf sched timehist -i "$base.data" 2>/dev/null |
			awk '$3 ~ /^(mpsc-carrier-|ForkJoi\.\.rker-)/ && $(NF - 1) + 0 > 1'
	} >"$base.waits" || true
}

# perf record of the cycles over the measure, minus 3 seconds at each end. Its report waits for the
# JVM to exit, which writes the map of the JIT-compiled code. One line per function, with its cycles.
walk_record() {
	local s=$1 pid=$2 out=$3
	wait_line "$pid" "$out" measure || return 0
	sleep 3
	perf record -e cycles -F 1000 -p "$pid" -o "$RUNS/$CASE-walk-$s.data" -- sleep $((MEASURE - 6)) \
		>"$RUNS/$CASE-walk-$s.record.log" 2>&1 || true
	while kill -0 "$pid" 2>/dev/null; do sleep 1; done
	DEBUGINFOD_URLS= perf report -i "$RUNS/$CASE-walk-$s.data" --stdio --sort sym --show-total-period \
		>"$OUT/$CASE-walk-$s.txt" 2>&1 || true
}

# The stat columns of a run, from its perf stat file: "instructions | cycles | requests". The
# counts are summed over the server's threads: the client-* threads are the load, not the server.
# The requests are the rate times the window of perf stat.
stat_counts() {
	awk -F, -v req=$((RATE * (MEASURE - 6))) '$1 !~ /^client-/ && $2 ~ /^[0-9]+$/ { sum[$4] += $2 }
		END {
			if (sum["cycles"] > 0) printf "%.0f | %.0f | %d", sum["instructions"], sum["cycles"], req
			else printf "no count | |"
		}' "$1"
}

# The c2c columns of a run, copied from its report: "Load Operations | Load Remote HITM | Load
# DRAM", the last one being Load Local DRAM plus Load Remote DRAM.
c2c_counts() {
	awk -F: '
		{ gsub(/[ ,]/, "", $2) }
		/^ *Load Operations/ { loads = $2 }
		/^ *Load Remote HITM/ { hitm = $2 }
		/^ *Load Local DRAM|^ *Load Remote DRAM/ { dram += $2 }
		END {
			if (loads > 0) printf "%d | %d | %d", loads, hitm, dram
			else printf "no sample | |"
		}' "$1"
}

# walk_failed <report>: true when perf could not read its record (an empty file, or no data).
walk_failed() {
	[ ! -s "$1" ] || grep -q 'failed to process sample\|data size field is 0' "$1"
}

# The walk columns of a run, from its perf report: "walk cycles | requests". walk cycles is the
# sum of the column Period on the lines of UserGroupActor.walk. The requests are the rate times the
# window of perf record.
walk_counts() {
	awk -v req=$((RATE * (MEASURE - 6))) '
		/UserGroupActor\.walk\(/ { gsub(/,/, "", $2); if ($2 ~ /^[0-9]+$/) { cycles += $2; found = 1 } }
		END {
			if (found) printf "%.0f | %d", cycles, req
			else printf "no sample of the walk |"
		}' "$1"
}

# The heap used at exit of an epsilon run, in MiB, from its GC log: Epsilon writes the line
# "space 12582912K,  33% used [<start>, <top>, <end>)", and the heap used is top - start.
epsilon_heap() {
	local line start top
	line=$(grep -E 'space [0-9]+K, +[0-9]+% used \[' "$1" | tail -1)
	[ -n "$line" ] || return 0
	start=$(echo "$line" | sed -E 's/.*\[(0x[0-9a-f]+), (0x[0-9a-f]+),.*/\1/')
	top=$(echo "$line" | sed -E 's/.*\[(0x[0-9a-f]+), (0x[0-9a-f]+),.*/\2/')
	echo $(((top - start) / 1048576))
}

# row <case> <label> <scheduler> <depth> [c2c|stat|walk|epsilon|ramp]: the line of one run in rows.md,
# from its files: the console, the GC log, and the perf stat file, the c2c or the walk report. The
# servlet runs have no depth: an empty <depth>.
row() {
	local c=$1 label=$2 s=$3 depth=$4 mode=${5:-} name=$1-$2-$3${4:+-$4} gcs late stats=" | | " c2cs=" | | " heap= walks=" | " fast=
	# The full GCs of the StackChunk counts are not the run's.
	gcs=$(grep Pause "$RUNS/$name.gc.log" | grep -vc 'Heap Inspection' || true)
	late=$(grep -q 'did not keep up\|no backend response' "$RUNS/$name.out" && echo "not a measurement" || echo)
	# A run that recorded perf sched has a p99 of its own, several times higher.
	[ ! -e "$RUNS/$name.perf-sched.latency" ] || late="${late:+$late; }perf sched run"
	[ "$mode" != c2c ] || c2cs=$(c2c_counts "$OUT/$c-c2c-$s.txt")
	[ "$mode" != stat ] || stats=$(stat_counts "$RUNS/$c-stat-$s.csv")
	[ "$mode" != epsilon ] || heap=$(epsilon_heap "$RUNS/$name.gc.log")
	if [ "$mode" = walk ]; then
		if walk_failed "$OUT/$c-walk-$s.txt"; then
			late="${late:+$late; }perf record failed"
		else
			walks=$(walk_counts "$OUT/$c-walk-$s.txt")
		fi
	fi
	[ "$mode" != ramp ] || fast=$(fast_rate "$RUNS/$name.out")
	awk -v c="$c" -v s="$s" -v d="$depth" -v r="$label" -v gcs="$gcs" -v late="$late" -v stats="$stats" -v c2cs="$c2cs" \
		-v heap="$heap" -v walks="$walks" -v fast="$fast" '
		/^ramp +kept up with /      { held = $5; gsub(/,/, "", held) }
		/^throughput/  { gsub(/,/, "", $2); rps = $2 }
		/^cpu /        { cpu = $2 }
		# "migrations unknown": a fraud detector did not answer in time. Left empty.
		/^migrations/  { mig = $2 ~ /%$/ ? $2 : "" }
		/^latency/     { p50 = $3; p99 = $7; p999 = $9 }
		/^stackchunks/ { chunks = $2 " → " $7 }
		/^backend cpu/ { bcpu = $3 }
		END { printf "| %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |\n",
			c, s, d, r, rps, cpu, mig, p50, p99, p999, gcs, stats, c2cs, chunks, late, heap, walks, held, bcpu, fast }' "$RUNS/$name.out"
}

# resummarize: --summary-only. Writes again the tables of $OUT/summary.md, from the files of its
# runs: one line per run in rows.md, as run does, then the tables. The header and The runs stay as
# they are, but for the lines that both benchmarks share, written again. The schedulers are those
# of the files. The other options must be those of the campaign: the tables use them.
resummarize() {
	local f name rest c s d label mode found
	[ -n "$OUT" ] && [ -f "$OUT/summary.md" ] || die "--summary-only needs --out <dir>, the directory of a campaign"
	RUNS=$OUT/runs
	# The measures and the ramps of the campaign, from its files: an older one may have more
	# measures than ramps.
	REPS=$(ls "$RUNS" | grep -v -- '-r[0-9]*-ramp-' | sed -n 's/.*-r\([0-9][0-9]*\)-.*\.out$/\1/p' | sort -n | tail -1)
	RAMP_RUNS=$(ls "$RUNS" | sed -n 's/.*-r\([0-9][0-9]*\)-ramp-.*\.out$/\1/p' | sort -n | tail -1)
	REPS=${REPS:-0} RAMP_RUNS=${RAMP_RUNS:-0}
	((REPS + RAMP_RUNS > 0)) || die "no run r1 or r1-ramp in $RUNS"
	: >"$OUT/rows.md"
	for f in "$RUNS"/*.out; do
		name=$(basename "$f" .out)
		for c in "${CASES[@]}"; do
			c=${c%%:*}
			[[ $name == "$c"-* ]] || continue
			rest=${name#"$c"-} d=
			if [ -n "$CASE_DEPTH" ]; then
				[[ $rest =~ -([0-9]+)$ ]] || continue
				d=${BASH_REMATCH[1]} rest=${rest%-"$d"}
			fi
			for s in $KNOWN_SCHEDULERS; do
				label=${rest%-"$s"}
				[ "$label" != "$rest" ] && [[ $label =~ ^(r[0-9]+|r[0-9]+-ramp|c2c|stat|walk|epsilon)$ ]] || continue
				case $label in
					*-ramp) mode=ramp ;;
					r[0-9]*) mode= ;;
					*) mode=$label ;;
				esac
				row "$c" "$label" "$s" "$d" "$mode" >>"$OUT/rows.md"
			done
		done
	done
	# The schedulers of the campaign, in the usual order: those with a run in rows.md.
	found=
	for s in $KNOWN_SCHEDULERS; do
		grep -q "^| [^|]* | $s |" "$OUT/rows.md" && found+="${found:+ }$s"
	done
	[ "$SCHEDULERS_GIVEN" = 1 ] || SCHEDULERS=$found
	{
		# The header and The runs, with the shared lines of shared_lines written again.
		SHARED=$(shared_lines) awk '
			/^## At a glance/ { exit }
			/^- Open loop:/ { print ENVIRON["SHARED"]; skip = 1; next }
			skip && /^- The JDK.s poller mode/ { skip = 0; next }
			!skip { sub(/ +$/, ""); print }' "$OUT/summary.md"
		summary_tables
		waits_table
		[ "$STEP" = 0 ] || ramp_table
	} >"$OUT/summary.md.new"
	mv "$OUT/summary.md.new" "$OUT/summary.md"
	rm -f "$OUT/rows.md"
	echo "$BENCH benchmark: $OUT/summary.md"
}

# waits_table: the section Carrier waits, from the files runs/*.schedstat.csv: one line per run.
# Nothing when there is no such file (not Linux, or an older campaign).
waits_table() {
	local c d s f name label line ps any=0 cases=() depths=("") files out=
	for c in "${CASES[@]}"; do cases+=("${c%%:*}"); done
	[ -z "$CASE_DEPTH" ] || depths=("$CASE_DEPTH" 0)
	for c in "${cases[@]}"; do
		for d in "${depths[@]}"; do
			for s in $SCHEDULERS; do
				files=$(ls "$RUNS"/"$c"-r*-"$s"${d:+-$d}.schedstat.csv 2>/dev/null | sort -V || true)
				for f in $files; do
					name=$(basename "$f" .schedstat.csv)
					label=${name#"$c"-}; label=${label%"-$s"${d:+-$d}}
					# waits_of: carriers samples waiting worst lowest highest
					line=$(waits_of "$f")
					set -- $line
					any=1
					ps=
					if [ -e "$RUNS/$name.perf-sched.latency" ]; then ps="runs/$name.perf-sched.*"; fi
					out+="$c|$d|$s|$label|$1|$2|$3|$4|$5|$6|$ps"$'\n'
				done
			done
		done
	done
	[ "$any" = 1 ] || return 0
	echo
	echo "## Carrier waits"
	echo
	if [ "$BENCH" = user ]; then
		echo "| case | scheduler | depth | run | carriers | samples | samples waiting >= $WAIT_LIMIT% | worst sample | wait ms per carrier | waits | perf sched |"
		echo "|---|---|---|---|---|---|---|---|---|---|---|"
	else
		echo "| scheduler | run | carriers | samples | samples waiting >= $WAIT_LIMIT% | worst sample | wait ms per carrier | waits | perf sched |"
		echo "|---|---|---|---|---|---|---|---|---|"
	fi
	printf '%s' "$out" | awk -F'|' -v user="$([ "$BENCH" = user ] && echo 1 || echo 0)" '
		NF > 1 {
			lo = $9; hi = $10; rng = lo == hi ? lo : lo "–" hi
			verdict = $7 == 0 ? "none" : "yes"
			tail = sprintf(" %s | %s | %s | %s%% | %s | %s | %s |", $5, $6, $7, $8, rng, verdict, $11)
			if (user) printf "| %s | %s | %s | %s |%s\n", $1, $3, $2, $4, tail
			else printf "| %s | %s |%s\n", $3, $4, tail
		}'
	echo
	echo "A carrier is a thread of the scheduler: mpsc-carrier-<n>, or a worker of the JDK's ForkJoinPool. Each of"
	echo "the runs/<run>.schedstat.csv files has, every 100 ms, one line per carrier: the field wait_ns of"
	echo "/proc/<pid>/task/<tid>/schedstat, the time that thread has waited for a CPU while ready to run, since it"
	echo "started. A sample is one carrier over one interval between two reads: its wait is the growth of wait_ns,"
	echo "as a share of the interval. Each line also has run_ns, the time that thread has run on a CPU: how busy"
	echo "each carrier was. No table uses it yet."
	echo
	echo "- carriers: the carrier threads found. samples: the intervals counted, all carriers together, without the first of each carrier (the JVM is starting then)."
	echo "- samples waiting >= $WAIT_LIMIT%: the samples in which a carrier waited for a CPU for at least $WAIT_LIMIT% of the"
	echo "  interval. Two carriers sharing one CPU take turns, each waiting about half of the time: stacked"
	echo "  carriers make such samples. worst sample: the highest share of one interval spent waiting."
	echo "- wait ms per carrier: over the whole run, the lowest and the highest total wait of a carrier."
	echo "- waits: yes when a sample waited. The run is then worth a second look with --perf-sched."
	echo "- perf sched: the files of a run made with --perf-sched: .latency, the delays of every thread; .waits, the"
	echo "  times a carrier waited more than 1 ms, with the CPU it was on; .data, the recording, not published."
	echo "  A run with perf sched is not a measurement: its p99 is several times higher."
	echo "The measures and the ramps are sampled, over their warm-up too; the perf runs are not."
	echo "Step by step: [Where the numbers come from](../campaigns.md#where-the-numbers-come-from)."
}

# The sections of the summary after "The runs", from rows.md: perf stat, perf c2c, the walk, the controls,
# and in short the CPU and the latency. One line per case and scheduler. Each section says where
# its numbers come from, and shows the counts that the other columns are computed from.
summary_tables() {
	local names=() c
	for c in "${CASES[@]}"; do names+=("${c%%:*}"); done
	SCHEDULER_LINES=$(scheduler_lines) WALK_NOTE=$(cat "$OUT/walk-note.md" 2>/dev/null || true) awk -F'|' -v cases="${names[*]}" -v order="$SCHEDULERS" -v depth="$CASE_DEPTH" -v reps="$REPS" \
		-v rate="$RATE" -v window=$((MEASURE - 6)) -v ramp="$STEP" -v ramps="$RAMP_RUNS" -v perf="$PERF" -v limit="$(p99_limit)" -v user="$([ "$BENCH" = user ] && echo 1 || echo 0)" '
		function trim(v) { gsub(/^ +| +$/, "", v); return v }
		function keep(k, v) {
			if (!(k in lo) || v + 0 < lo[k]) lo[k] = v + 0
			if (!(k in hi) || v + 0 > hi[k]) hi[k] = v + 0
		}
		function range(k, fmt,   a, b) {
			if (fmt == "") fmt = "%.0f"
			a = sprintf(fmt, lo[k]); b = sprintf(fmt, hi[k])
			return a == b ? a : a "–" b
		}
		function share(a, b) { return b > 0 ? sprintf("%.2f%%", a / b * 100) : "" }
		# 193826125512 -> 193,826,125,512
		function group(v,   out) {
			v = sprintf("%.0f", v); out = ""
			while (length(v) > 3) { out = "," substr(v, length(v) - 2) out; v = substr(v, 1, length(v) - 3) }
			return v out
		}
		function grange(k,   a, b) { a = group(lo[k]); b = group(hi[k]); return a == b ? a : a "–" b }
		# A rate of the ramp, always a whole number of thousands: 170000 -> 170k
		function kilo(v) { return v % 1000 == 0 ? group(v / 1000) "k" : group(v) }
		function mean(k) { return cpu[k] / n[k] }
		# n: the runs that are a measurement. all: every run, for Controls.
		function measured(k) { return n[k] > 0 }
		# The mean of the valid runs, and which ones when some are left out: "64.65 (r2)".
		function avgcell(k) { return sprintf("%.2f", mean(k)) part(k) }
		# The runs kept, when some are left out: " (r2)". Every cell of such a row carries it.
		function part(k) { return late[k] == "" ? "" : " (" good[k] ")" }
		# The note of a perf run: its own only. It is a run of its own.
		function pnote(cs, own) { return own != "" ? "this run: " own : "" }
		# "| <case> | <scheduler> | <depth> |" for the user benchmark, "| <scheduler> |" for the servlet one.
		function lead(c, s, d) { return user ? sprintf("| %s | %s | %s |", c, s, d) : sprintf("| %s |", s) }
		function plead(c, s) { return user ? sprintf("| %s | %s |", c, s) : sprintf("| %s |", s) }
		{ for (i = 2; i <= 26; i++) f[i] = trim($i); c = f[2]; s = f[3]; d = f[4]; r = f[5]; cs = c SUBSEP s }
		# A run that is not a measurement counts in Controls only: its numbers are left out of the others.
		r ~ /^r[0-9]+$/ {
			k = cs SUBSEP d; all[k]++
			keep(k SUBSEP "rps", f[6]); keep(k SUBSEP "gcs", f[12])
			if (f[20] != "") { late[k] = late[k] (late[k] == "" ? "" : ", ") r; next }
			n[k]++; cpu[k] += f[7]; good[k] = good[k] (good[k] == "" ? "" : ", ") r
			if (f[8] != "") { mig[k] += f[8]; nmig[k]++ } else unknown = 1
			keep(k SUBSEP "cpu", f[7]); keep(k SUBSEP "p50", f[9])
			keep(k SUBSEP "p99", f[10]); keep(k SUBSEP "p999", f[11])
			if (f[25] != "") keep(k SUBSEP "bcpu", f[25])
		}
		r == "stat" { stat[cs] = 1; ins[cs] = f[13]; cyc[cs] = f[14]; req[cs] = f[15]; snote[cs] = f[20] }
		r == "walk" { wrun[cs] = 1; wcyc[cs] = f[22]; wreq[cs] = f[23]; wnote[cs] = f[20] }
		r == "epsilon" { eps[cs] = 1; ecpu[cs] = f[7]; enote[cs] = f[20]; eheap[cs] = f[21] }
		r ~ /^r[0-9]+-ramp$/ { held[cs, substr(r, 2) + 0] = f[24] == "" ? "none" : f[24]; fast[cs, substr(r, 2) + 0] = f[26] }
		r == "c2c" {
			c2c[cs] = 1; cmig[cs] = f[8]; loads[cs] = f[16]; hitm[cs] = f[17]; dram[cs] = f[18]
			chunks[cs] = f[19]; cnote[cs] = f[20]
		}
		END {
			nc = split(cases, cas, " "); ns = split(order, sch, " ")
			# With one repetition, a range or a mean is just the value of r1.
			runs = reps == 1 ? "r1" : reps == 2 ? "r1 and r2" : "r1 to r" reps
			span = reps == 1 ? "the value of r1" : "the lowest and the highest of " runs
			avg = reps == 1 ? "the value of r1" : "the mean of " runs
			at = user ? " at depth " depth : ""
			# The files of a run: runs/<case>-<run>-<scheduler>-<depth>, or runs/servlet-<run>-<scheduler>.
			file = user ? "runs/<case>-<run>-<scheduler>-<depth>" : "runs/servlet-<run>-<scheduler>"
			pfile = user ? "<case>-%s-<scheduler>" : "servlet-%s-<scheduler>"

			step = "Step by step: [Where the numbers come from](../campaigns.md#where-the-numbers-come-from)."

			print "## At a glance"
			print ""
			# The columns case by case: all those of the first case, then those of the next.
			# --ramps-only: no measure, so no cpu column, no In short and no Controls.
			printf "| scheduler |"
			for (a = 1; a <= nc; a++) {
				name = user ? cas[a] : "servlet"
				if (reps > 0) printf " %s, cpu µs/req |", name
				if (ramp > 0) printf " %s, max req/s | %s, max req/s with p99 < %s |", name, name, limit
			}
			print ""
			printf "|---|"
			for (a = 1; a <= nc; a++) {
				if (reps > 0) printf "---|"
				if (ramp > 0) printf "---|---|"
			}
			print ""
			for (i = 1; i <= ns; i++) {
				printf "| %s |", sch[i]
				for (a = 1; a <= nc; a++) {
					if (reps > 0) {
						k = cas[a] SUBSEP sch[i] SUBSEP depth
						printf " %s |", !all[k] ? "" : measured(k) ? avgcell(k) : "not a measurement"
					}
					if (ramp == 0) continue
					# One value per ramp, in round order, without spaces so that a cell never wraps: r1/r2...
					cs = cas[a] SUBSEP sch[i]; v = ""; w = ""
					for (k = 1; k <= ramps; k++) {
						if ((cs, k) in held) v = v (v == "" ? "" : "/") (held[cs, k] == "none" ? "none" : kilo(held[cs, k]))
						if ((cs, k) in fast) w = w (w == "" ? "" : "/") (fast[cs, k] == "none" ? "none" : kilo(fast[cs, k]))
					}
					printf " %s | %s |", v, w
				}
				print ""
			}
			print ""
			if (reps > 0) print "cpu µs/req" at ", " avg ", as in In short."
			if (ramp > 0) {
				print "max req/s: the highest rate kept up with by the ramp of each round" at ", r1/r2 ...: the"
				print "`ramp kept up with` line of its console, as in The ramp."
				print "max req/s with p99 < " limit ": a rate with an acceptable latency. In each ramp run, from the first step"
				print "up, the last step kept up with before the first step whose p99 is above " limit ": the `latency`"
				print "lines of its console, step by step. none: the p99 of the first step is already above."
			}
			print ""
			print ENVIRON["SCHEDULER_LINES"]
			if (reps == 0) exit

			print ""
			print "## In short"
			print ""
			if (user) {
				print "| case | scheduler | depth | cpu µs/req | cpu range | vs jdk | p50 µs | p99 µs | p99.9 µs | migrations | backend CPUs |"
				print "|---|---|---|---|---|---|---|---|---|---|---|"
			} else {
				print "| scheduler | cpu µs/req | cpu range | vs jdk | p50 µs | p99 µs | p99.9 µs | migrations | backend CPUs |"
				print "|---|---|---|---|---|---|---|---|---|"
			}
			for (a = 1; a <= nc; a++) for (j = 0; j < 1 + user; j++) for (i = 1; i <= ns; i++) {
				cs = cas[a] SUBSEP sch[i]; d = j == 0 ? depth : 0; k = cs SUBSEP d
				if (!all[k]) continue
				if (!measured(k)) {
					printf "%s not a measurement | | | | | | | |\n", lead(cas[a], sch[i], d)
					continue
				}
				jk = cas[a] SUBSEP "jdk" SUBSEP d
				vs = sch[i] != "jdk" && measured(jk) ? sprintf("%+.1f%%", (mean(k) / mean(jk) - 1) * 100) : ""
				printf "%s %s | %s | %s | %s | %s | %s |", lead(cas[a], sch[i], d), avgcell(k),
					range(k SUBSEP "cpu", "%.2f") part(k), vs, grange(k SUBSEP "p50") part(k), grange(k SUBSEP "p99") part(k),
					grange(k SUBSEP "p999") part(k)
				printf " %s |", nmig[k] ? sprintf("%.1f%%", mig[k] / nmig[k]) part(k) : "unknown"
				printf " %s |\n", ((k SUBSEP "bcpu") in lo ? range(k SUBSEP "bcpu", "%.2f") part(k) : "")
			}
			print ""
			print "```"
			print "vs jdk = cpu µs/req / cpu µs/req of jdk, same " (user ? "case and depth" : "rate") ", - 1"
			print "```"
			print ""
			print "From the console of each run, " file ".out: cpu µs/req, the `cpu` line; latencies, the"
			if (user) {
				print "`latency` line; migrations, the `migrations` line; backend CPUs, the `backend cpu` line: the CPU time of the"
				print "backend process, read from /proc, divided by the length of the measure. cpu µs/req and"
				print "migrations: " avg ". cpu range, backend CPUs and"
			} else {
				print "`latency` line; migrations, the `migrations` line, the fraud detectors only; backend CPUs, the"
				print "`backend cpu` line: the CPU time of the backend process, read from /proc, divided by the length of"
				print "the measure. cpu µs/req and migrations: " avg ". cpu range, backend CPUs and"
			}
			print "latencies: " span ". vs jdk is empty when jdk is not a measurement."
			if (unknown) print "migrations unknown: a fraud detector did not answer in time; the mean is that of the other runs."
			print "When a run is not a measurement, its numbers are not in this table: the mean is that of the"
			print "other runs, named in parentheses after it, as (r2). The column note of Controls says which run"
			print "was left out."
			print step

			print ""
			print "## Controls"
			print ""
			if (user) {
				print "| case | scheduler | depth | req/s | GCs | live StackChunks | note |"
				print "|---|---|---|---|---|---|---|"
			} else {
				print "| scheduler | req/s | GCs | note |"
				print "|---|---|---|---|"
			}
			for (a = 1; a <= nc; a++) for (j = 0; j < 1 + user; j++) for (i = 1; i <= ns; i++) {
				cs = cas[a] SUBSEP sch[i]; d = j == 0 ? depth : 0; k = cs SUBSEP d
				if (!all[k]) continue
				which = late[k]
				if (d == depth && cnote[cs] != "") which = which (which == "" ? "" : ", ") "c2c run"
				if (d == depth && snote[cs] != "") which = which (which == "" ? "" : ", ") "stat run"
				if (d == depth && wnote[cs] != "") which = which (which == "" ? "" : ", ") "walk run"
				if (d == depth && enote[cs] != "") which = which (which == "" ? "" : ", ") "epsilon run"
				note = which == "" ? "" : "not a measurement (" which ")"
				if (user)
					printf "%s %s | %s | %s | %s |\n", lead(cas[a], sch[i], d), grange(k SUBSEP "rps"),
						range(k SUBSEP "gcs"), (d == depth ? chunks[cs] : ""), note
				else
					printf "%s %s | %s | %s |\n", lead(cas[a], sch[i], d), grange(k SUBSEP "rps"), range(k SUBSEP "gcs"), note
			}
			print ""
			print "From the files of each run, in runs/. req/s: the `throughput` line of its console. GCs: the Pause"
			if (user) {
				print "lines of its GC log, less the full GCs of the StackChunk counts. live StackChunks: the"
				print "`stackchunks` line of the console of the c2c run, during the warm-up → after the measure. req/s and"
				print "GCs: " span ". A run is not a measurement when its console says it could not keep up"
				print "with its rate, its clients sent too late, or a GET failed."
			} else {
				print "lines of its GC log. req/s and GCs: " span ". A run is not a measurement when its console"
				print "says it could not keep up with its rate, some requests got no 200, or its clients sent too"
				print "late."
			}
			print step

			# --no-perf: no stat, c2c, walk or epsilon run, so none of their sections.
			if (!perf) exit

			print ""
			print "## perf stat"
			print ""
			print (user ? "| case " : "") "| scheduler | instructions/req | IPC | cycles per instruction | cycles/req | instructions | cycles | requests | note |"
			print (user ? "|---" : "") "|---|---|---|---|---|---|---|---|---|"
			for (a = 1; a <= nc; a++) for (i = 1; i <= ns; i++) {
				cs = cas[a] SUBSEP sch[i]
				if (!stat[cs]) continue
				if (cyc[cs] + 0 > 0 && req[cs] + 0 > 0)
					printf "%s %s | %.2f | %.2f | %s | %s | %s | %s | %s |\n", plead(cas[a], sch[i]), group(ins[cs] / req[cs]),
						ins[cs] / cyc[cs], cyc[cs] / ins[cs], group(cyc[cs] / req[cs]), group(ins[cs]), group(cyc[cs]),
						group(req[cs]), pnote(cs, snote[cs])
				else
					printf "%s | | | | %s | | | %s |\n", plead(cas[a], sch[i]), ins[cs], pnote(cs, snote[cs])
			}
			print ""
			print "```"
			print "instructions/req       = instructions / requests"
			print "cycles/req             = cycles / requests"
			print "IPC                    = instructions / cycles"
			print "cycles per instruction = cycles / instructions = 1 / IPC"
			print "```"
			print ""
			print "The stat run of each scheduler" at ". instructions and cycles: the counts of perf"
			print "stat, summed over the server'"'"'s threads (every thread but client-*), in"
			print "runs/" sprintf(pfile, "stat") ".csv. requests: " group(rate) " req/s × " window " s, the window of perf stat."
			print step

			print ""
			print "## perf c2c"
			print ""
			if (user) {
				print "| case | scheduler | migrations | other L3 | DRAM | Load Operations | Load Remote HITM | Load DRAM | note |"
				print "|---|---|---|---|---|---|---|---|---|"
			} else {
				print "| scheduler | other L3 | DRAM | Load Operations | Load Remote HITM | Load DRAM | note |"
				print "|---|---|---|---|---|---|---|"
			}
			for (a = 1; a <= nc; a++) for (i = 1; i <= ns; i++) {
				cs = cas[a] SUBSEP sch[i]
				if (!c2c[cs]) continue
				printf "%s", plead(cas[a], sch[i])
				if (user) printf " %s |", cmig[cs]
				if (loads[cs] ~ /^[0-9]+$/)
					printf " %s | %s | %s | %s | %s | %s |\n", share(hitm[cs], loads[cs]), share(dram[cs], loads[cs]),
						group(loads[cs]), group(hitm[cs]), group(dram[cs]), pnote(cs, cnote[cs])
				else
					printf " | | %s | | | %s |\n", loads[cs], pnote(cs, cnote[cs])
			}
			print ""
			print "```"
			print "other L3 = Load Remote HITM / Load Operations"
			print "DRAM     = Load DRAM / Load Operations"
			print "```"
			print ""
			print "The c2c run of each scheduler" at ". Load Operations, Load Remote HITM and Load DRAM"
			print "are copied from its report, " sprintf(pfile, "c2c") ".txt, block Trace Event Information:"
			print ""
			print "- Load Operations: the memory loads that perf sampled."
			print "- Load Remote HITM: among them, the loads that took their line from behind another L3,"
			print "  because a core there had modified it."
			print "- Load DRAM: among them, the loads served by the memory (Load Local DRAM + Load Remote DRAM)."
			if (user) {
				print ""
				print "migrations: the `migrations` line of the console of the c2c run, runs/<case>-c2c-<scheduler>-" depth ".out."
			}
			print step

			if (!user) exit

			print ""
			print "## Walk"
			print ""
			print "| case | scheduler | walk cycles/req | walk cycles | requests | note |"
			print "|---|---|---|---|---|---|"
			for (a = 1; a <= nc; a++) for (i = 1; i <= ns; i++) {
				cs = cas[a] SUBSEP sch[i]
				if (!wrun[cs]) continue
				if (wcyc[cs] ~ /^[0-9]+$/ && wreq[cs] + 0 > 0)
					printf "| %s | %s | %s | %s | %s | %s |\n", cas[a], sch[i], group(wcyc[cs] / wreq[cs]),
						group(wcyc[cs]), group(wreq[cs]), pnote(cs, wnote[cs])
				else
					printf "| %s | %s | | %s | | %s |\n", cas[a], sch[i], wcyc[cs], pnote(cs, wnote[cs])
			}
			print ""
			print "```"
			print "walk cycles/req = walk cycles / requests"
			print "```"
			print ""
			print "The walk run of each scheduler, at depth " depth ": the same run, with UserGroupActor.walk kept out"
			print "of line (-XX:CompileCommand=dontinline), so that it has a name of its own. walk cycles: the"
			print "cycles that perf record gives to UserGroupActor.walk, the column Period of its report,"
			print "<case>-walk-<scheduler>.txt. It is only the walk: the scheduler and the kernel are not in it."
			print "requests: " group(rate) " req/s × " window " s, the window of perf record."
			# walk-note.md, when there: where some walk runs come from, if not from this campaign.
			if (ENVIRON["WALK_NOTE"] != "") { print ""; print ENVIRON["WALK_NOTE"]; print "" }
			print step

			print ""
			print "## Epsilon"
			print ""
			print "| case | scheduler | cpu µs/req G1 | cpu µs/req Epsilon | difference | heap used | note |"
			print "|---|---|---|---|---|---|---|"
			for (a = 1; a <= nc; a++) for (i = 1; i <= ns; i++) {
				cs = cas[a] SUBSEP sch[i]; k = cs SUBSEP depth
				if (!eps[cs]) continue
				g = measured(k) ? avgcell(k) : "not a measurement"
				e = enote[cs] == "" ? ecpu[cs] : "not a measurement"
				df = measured(k) && enote[cs] == "" ? sprintf("%+.2f", ecpu[cs] - mean(k)) : ""
				printf "| %s | %s | %s | %s | %s | %s | %s |\n", cas[a], sch[i], g, e, df,
					(eheap[cs] == "" ? "" : group(eheap[cs]) " MiB"), (enote[cs] == "" ? "" : "this run: " enote[cs])
			}
			print ""
			print "```"
			print "difference = cpu µs/req Epsilon - cpu µs/req G1"
			print "```"
			print ""
			print "The epsilon run of each scheduler, at depth " depth ": the same run with the Epsilon GC, which"
			print "frees nothing, so no GC runs. cpu µs/req G1: " avg ", as in In short. cpu µs/req Epsilon:"
			print "the `cpu` line of its console, runs/<case>-epsilon-<scheduler>-" depth ".out. heap used: from its GC log"
			print "(.gc.log), the line of the heap at exit \"space ... used [start, top, end)\", top - start."
			print step
		}' "$OUT/rows.md"
}

# ramp_steps <out>: each step of a ramp's console, one line each, tab-separated: asked req/s,
# achieved req/s, cpu µs/req, server cores, p50, p99, p99.9, max, backend CPUs, kept up. A try
# followed by a retry line is left out: the step is its last try.
ramp_steps() {
	awk -v OFS='\t' '
		function row() {
			if (asked != "") print asked, rps, us, cores, p50, p99, p999, max, backend, late ? "no" : "yes"
			asked = ""
		}
		function start(a) { row(); asked = a; rps = us = cores = p50 = p99 = p999 = max = backend = "-"; late = 0 }
		/^step / { start($2) }
		/^retry / { asked = "" }
		/^ramp +kept up with/ { row() }
		/^throughput / { rps = $2 }
		/^cpu / { us = $2; cores = $4; sub(/\(/, "", cores) }
		/^latency / { p50 = $3; p99 = $7; p999 = $9; max = $11 }
		/^backend cpu / { backend = $3 }
		/did not keep up|no backend response/ { late = 1 }
		END { row() }' "$1"
}

# fast_rate <out>: in a ramp's console, the last step kept up with before the first step whose p99
# is above $P99_LIMIT µs, or before the first step not kept up with. none: not even the first step.
fast_rate() {
	ramp_steps "$1" | awk -F'\t' -v limit="$P99_LIMIT" '
		$10 != "yes" || $6 == "-" || $6 + 0 > limit { exit }
		{ v = $1; gsub(/,/, "", v) }
		END { print (v == "" ? "none" : v) }'
}

# p99_limit: $P99_LIMIT for a reader: "1 ms", or "500 µs".
p99_limit() {
	((P99_LIMIT % 1000)) && echo "$P99_LIMIT µs" || echo "$((P99_LIMIT / 1000)) ms"
}

# The ramp section of the summary: one row per ramp run, per case and scheduler, with the last step
# kept up with and the first step missed. Every step is in the console of the run. The servlet
# benchmark has no case column.
ramp_table() {
	local c s out user=0 file
	[ "$BENCH" != user ] || user=1
	file="runs/<case>-r<n>-ramp-<scheduler>-$CASE_DEPTH.out"
	[ "$user" = 1 ] || file="runs/servlet-r<n>-ramp-<scheduler>.out"
	echo
	echo "## The ramp"
	echo
	[ "$user" = 0 ] || printf '| case '
	echo "| scheduler | run | retries | kept up with req/s | cpu µs/req | p99 µs | missed req/s | achieved req/s | p99 µs |"
	[ "$user" = 0 ] || printf '|---'
	echo "|---|---|---|---|---|---|---|---|---|"
	for c in "${CASES[@]}"; do
		for s in $SCHEDULERS; do
			for ((r = 1; r <= RAMP_RUNS; r++)); do
				out=$RUNS/${c%%:*}-r$r-ramp-$s${CASE_DEPTH:+-$CASE_DEPTH}.out
				[ -f "$out" ] || continue
				# ramp_steps fields: 1 asked, 2 achieved, 3 cpu µs/req, 6 p99, 10 kept up.
				ramp_steps "$out" | awk -F'\t' -v c="${c%%:*}" -v s="$s" -v run="r$r" -v user="$user" \
					-v retries="$(grep -c '^retry ' "$out")" '
					$10 == "yes" { held = $1; us = $3; p99 = $6 }
					$10 == "no" && miss == "" { miss = $1; got = $2; mp99 = $6 }
					END {
						printf (user ? "| " c " | " s " | " run : "| " s " | " run)
						printf " | %s", retries
						if (held == "") printf " | none | | "
						else printf " | %s | %s | %s", held, us, p99
						if (miss == "") print " | - | | |"
						else printf " | %s | %s | %s |\n", miss, got, mp99
					}'
			done
		done
	done
	echo
	echo "From the console of each ramp run$([ "$user" = 0 ] || echo ", at depth $CASE_DEPTH"), $file: from $RATE req/s,"
	echo "$STEP req/s more at each step, ${STEP_SECONDS}s measured, until a step is not kept up with$([ "$MAX_RATE" = 0 ] || echo " or above $MAX_RATE req/s")."
	echo "Each step is one block of the console, from its \`step\` line. The console has every step."
	echo
	echo "- retries: the steps tried again, the \`retry\` lines of the console. A step not kept up with is tried"
	echo "  again one time, once the JIT is quiet (its \`jit\` line); the table shows its last try."
	echo "- kept up with req/s: the last step kept up with, the \`ramp kept up with\` line. none: not even the first."
	echo "- cpu µs/req, p99 µs: at that step, the \`cpu\` and \`latency\` lines of its block."
	echo "- missed req/s: the next step, the first not kept up with: its block says it did not keep up$([ "$user" = 0 ] || echo ", or that a GET got no answer")."
	echo "  -: the ramp stopped at its last rate, with no step missed."
	echo "- achieved req/s, p99 µs: at that missed step, the \`throughput\` and \`latency\` lines of its block."
}

# run <label> <scheduler> <depth> [c2c|stat|walk|epsilon|ramp]: one JVM of the case $CASE, its console in
# <case>-<label>-<scheduler>-<depth>.out, one line in rows.md. The servlet runs: no depth, and the
# case is servlet.
run() {
	local label=$1 s=$2 depth=$3 mode=${4:-} name=$CASE-$1-$2${3:+-$3} pid helpers=() main
	# The epsilon run: a GC that frees nothing, so no GC runs. Its log says the heap used at exit.
	local heap=(-Xms2g -Xmx2g -Xlog:gc:file="$RUNS/$name.gc.log")
	[ "$mode" != epsilon ] ||
		heap=(-XX:+UnlockExperimentalVMOptions -XX:+UseEpsilonGC -Xms12g -Xmx12g -Xlog:gc*:file="$RUNS/$name.gc.log")
	# The deopt log: timenanos is the clock of System.nanoTime, so its lines line up with the probes.
	local args=(--enable-native-access=ALL-UNNAMED "${heap[@]}" -XX:+AlwaysPreTouch -Dbench.connections="$CONNECTIONS"
		-Xlog:deoptimization=debug:file="$RUNS/$name.deopt.log":uptime,timenanos,level,tags)
	bench_args "$s" "$depth" "$mode"
	[ "$mode" != c2c ] || args+=(-XX:+UnlockDiagnosticVMOptions -XX:+DumpPerfMapAtExit)
	# The walk run: UserGroupActor.walk is never inlined into its caller, so perf sees it as one function.
	[ "$mode" != walk ] || args+=(-XX:+UnlockDiagnosticVMOptions -XX:+DumpPerfMapAtExit -XX:CompileCommand=quiet
		-XX:CompileCommand=dontinline,io.github.pderop.looma.examples.user.UserGroupActor::walk)
	${PIN[@]+"${PIN[@]}"} "$JAVA" "${args[@]}" -cp "$CP" "$main" >"$RUNS/$name.out" 2>&1 &
	pid=$!
	[ "$mode" != c2c ] || { c2c "$s" "$pid" "$RUNS/$name.out" & helpers+=($!); }
	[ "$mode" != stat ] || { stat "$s" "$pid" "$RUNS/$name.out" & helpers+=($!); }
	[ "$mode" != walk ] || { walk_record "$s" "$pid" "$RUNS/$name.out" & helpers+=($!); }
	[ "$mode" != ramp ] || { show_steps "$pid" "$RUNS/$name.out" "$name" & helpers+=($!); }
	# The wait of the carriers, in the measures and the ramps: not in the perf runs, nor the warm-up of the backend.
	if [ "$mode" = "" ] || [ "$mode" = ramp ]; then
		[ "$(uname -s)" != Linux ] || { schedstat_probe "$pid" "$RUNS/$name.schedstat.csv" & helpers+=($!); }
		[ "$PERF_SCHED" = 0 ] || { perf_sched_record "$pid" "$name" & helpers+=($!); }
	fi
	wait "$pid" || die "$name failed: see $RUNS/$name.out"
	# A helper that fails must not end the campaign: what it did is in its file.
	[ "${#helpers[@]}" = 0 ] || wait "${helpers[@]}" || true
	[ "$mode" = backend-warmup ] || row "$CASE" "$label" "$s" "$depth" "$mode" >>"$OUT/rows.md"
	echo "  $name done"
}


# c2c_runs <depth>: the c2c run of each scheduler. perf c2c record sometimes stops before it writes
# any sample: the run is made again, up to 3 times.
c2c_runs() {
	local depth=$1 s try
	for s in $SCHEDULERS; do
		for try in 1 2 3; do
			run c2c "$s" "$depth" c2c
			grep -q 'Load Operations' "$OUT/$CASE-c2c-$s.txt" && break
			[ "$try" = 3 ] || {
				grep -v "^| $CASE | $s | $depth | c2c |" "$OUT/rows.md" >"$OUT/kept.md" || true
				mv "$OUT/kept.md" "$OUT/rows.md"
			}
		done
	done
}

# walk_runs <depth>: the walk run of each scheduler. perf record can stop before it writes its
# data: the run is made again, up to 3 times.
walk_runs() {
	local depth=$1 s try
	for s in $SCHEDULERS; do
		for try in 1 2 3; do
			run walk "$s" "$depth" walk
			walk_failed "$OUT/$CASE-walk-$s.txt" || break
			[ "$try" = 3 ] || {
				grep -v "^| $CASE | $s | $depth | walk |" "$OUT/rows.md" >"$OUT/kept.md" || true
				mv "$OUT/kept.md" "$OUT/rows.md"
			}
		done
	done
}

# The lines of "The runs" that both benchmarks share: the load, the CPUs, the schedulers. From
# "- Open loop" to "- The JDK's poller mode": resummarize writes them again.
shared_lines() {
	echo "- Open loop: the clients send at a fixed rate. A latency is from the planned send time of a"
	echo "  request to its answer. cpu µs/req is the server's: the process minus the clients."
	echo "- Each carrier has a core to itself: the script refuses two carrier CPUs on one core."
	echo "- The schedulers: ${SCHEDULERS// /, }."
	echo "- The clients are pinned to their own CPUs."
	# One line: resummarize ends the shared lines at this one.
	echo "- The JDK's poller mode is not set. On Linux, the JDK then uses mode 4 under the MPSC scheduler (one epoll per carrier), and mode 2 under jdk (pollers that run as virtual threads)."
}

# skew_lines <actors> [count]: with --hot-carrier, what the skewed load is, for The runs. <actors>:
# "groups". [count]: how many there are, one per carrier by default.
skew_lines() {
	((HOT_CARRIER > 0)) || return 0
	local c=${#CARRIER_CPUS[@]} n=${2:-${#CARRIER_CPUS[@]}}
	if ((n == c)); then
		echo "A skewed load: the ${1%s} placed on carrier 0 gets $HOT_CARRIER% of the requests; the $((n - 1))"
	else
		echo "A skewed load: the $((n / c)) $1 placed on carrier 0 get $HOT_CARRIER% of the requests; the $((n - n / c))"
	fi
	echo "others share the rest. The \`skew\` line of each console says it."
}

# scheduler_lines: what each scheduler is, in one line, at the end of each At a glance.
scheduler_lines() {
	local s
	echo "### The schedulers"
	echo
	for s in $SCHEDULERS; do
		case $s in
		mpsc)
			echo "- mpsc: the JDK's MPSC scheduler (\`Carriers.mpsc(n)\`). The JDK decides where each thread runs:"
			echo "  on the carrier that starts or wakes it, unless an idle carrier steals it." ;;
		jdk) echo "- jdk: the JDK's default scheduler, **a ForkJoinPool** (\`Carriers.builtin(n)\`)." ;;
		esac
	done
}

# rounds_lines <depths> <perf runs> [<warm-up>]: the rounds, in "The runs" of both benchmarks.
rounds_lines() {
	local rounds="$ROUNDS rounds" ramp=
	[ "$ROUNDS" != 1 ] || rounds="one round"
	[ "$STEP" = 0 ] || ramp=", then a ramp (r<n>-ramp)"
	if [ "$RAMPS_ONLY" = 1 ]; then
		echo "Each scheduler ran $rounds$([ -z "$CASE_DEPTH" ] || echo " in each case"). A round: a ramp only (r<n>-ramp), in a JVM of"
		echo "its own, after $WARMUP seconds of warm-up${3:+, $3}, then until the JIT is quiet (at most 60 s more, the"
		echo "jit line of its console). No measure at $RATE req/s, and no perf run."
		return
	fi
	echo "Each scheduler ran $rounds$([ -z "$CASE_DEPTH" ] || echo " in each case"). A round: a measure at $RATE req/s${1:+, $1} (r<n>)$ramp."
	[ "$PERF" = 0 ] || echo "Round 1 also has, between the two: $2."
	echo "In a round, each of these goes through every scheduler before the next one starts. Each run is"
	echo "a JVM of its own: $WARMUP seconds of warm-up${3:+, $3}, then until the JIT is quiet (at most 60 s"
	echo "more, the jit line of its console), then $MEASURE seconds measured."
}

# The ramp, in "The runs" of both benchmarks.
ramp_lines() {
	[ "$STEP" = 0 ] && return
	echo
	echo "The ramp$([ -z "$CASE_DEPTH" ] || echo ", at depth $CASE_DEPTH"): after the warm-up, the rate starts at $RATE req/s and goes up by $STEP req/s at each step,"
	echo "${STEP_SECONDS} seconds measured, until a step is"
	echo "not kept up with$([ "$MAX_RATE" = 0 ] || echo " or above $MAX_RATE req/s"). Between two steps the clients go on sending, unmeasured: 2"
	echo "seconds for the late answers, then ${SETTLE_SECONDS} seconds to go up to the next rate."
}
