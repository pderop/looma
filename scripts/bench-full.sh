#!/usr/bin/env bash
#
# Runs every benchmark of docs/results/summary.md, one after the other: the user benchmark, the
# servlet one, then the servlet one with a skewed load. Each one runs mpsc and jdk, or the
# schedulers given. Each benchmark writes its campaign in bench/<name>-<build>-<date>-<time>/, and
# its console in console.log there.
#
#   scripts/bench-full.sh                       # a long run: start it in tmux
#   scripts/bench-full.sh --schedulers mpsc     # only these schedulers
#   scripts/bench-full.sh -n                    # dry run: print the commands, run nothing
#
# Then publish them: the script prints the command, with the date of this run, so that no older
# campaign in bench/ is published with them.
#
#   scripts/publish.sh bench/*-<date>-<time>
#
# The JDK: the one of `sdk use java <jdk>` (JAVA_HOME), else the SDKMAN build 28-loom-mpsc-scheduler.
# <build> comes from its java line: build 28-internal-mpsc-scheduler-<commit> gives mpsc-scheduler.
# Prerequisite: the project built. A benchmark that fails does not stop the others: the script
# names it at the end.

set -euo pipefail

cd "$(dirname "$0")/.."

die() { echo "bench-full.sh: $*" >&2; exit 1; }

DRY=0
SCHEDULERS=()
while (($#)); do
	case $1 in
		-n) DRY=1 ;;
		--schedulers)
			[ $# -ge 2 ] || die "--schedulers needs a list"
			SCHEDULERS=(--schedulers "$2")
			shift
			;;
		-h | --help) sed -n '3,/^$/s/^# \{0,1\}//p' "$0"; exit 0 ;;
		*) die "unknown option $1 (try --help)" ;;
	esac
	shift
done

SDK_JAVA=${SDKMAN_DIR:-$HOME/.sdkman}/candidates/java
JDK=${JAVA_HOME:-$SDK_JAVA/28-loom-mpsc-scheduler}
if ((DRY == 0)); then
	[ -x "$JDK/bin/java" ] || die "no JDK at $JDK"
	mkdir -p bench
fi

# The build of the JDK, for the names: "build 28-internal-mpsc-scheduler-<commit>" gives mpsc-scheduler.
BUILD=$("$JDK/bin/java" -version 2>&1 | sed -n 's/.*(build [0-9]*-internal-\([^ ),]*\).*/\1/p' \
	| head -1 | sed 's/-[0-9a-f]\{7,\}$//' || true)
BUILD=${BUILD:-$(basename "$JDK")}

STAMP=$(date +%Y%m%d-%H%M%S)
FAILED=()

# bench <name> <command>...: one benchmark, on $JDK, into bench/<name>-$BUILD-$STAMP.
# The console goes to a log first, then into the campaign once it exists.
bench() {
	local out=bench/$1-$BUILD-$STAMP
	shift
	echo "== $out"
	echo "   LOOM_JDK_HOME=$JDK $* --out $out"
	((DRY == 0)) || return 0
	LOOM_JDK_HOME=$JDK "$@" --out "$out" 2>&1 | tee "$out.log" || FAILED+=("$out")
	[ ! -d "$out" ] || mv "$out.log" "$out/console.log"
}

# The commands of docs/results/summary.md.
USER_ARGS=(--users-per-group 8000,200000 --depth 256 --rate 150000 --step 20000)
SERVLET_ARGS=(--containers 10 --rate 150000 --step 20000)
SKEWED_ARGS=(--hot-carrier 50 --containers 20 --rate 150000 --step 20000)

bench user scripts/bench-user.sh "${USER_ARGS[@]}" ${SCHEDULERS[@]+"${SCHEDULERS[@]}"}
bench servlet scripts/bench-servlet.sh "${SERVLET_ARGS[@]}" ${SCHEDULERS[@]+"${SCHEDULERS[@]}"}
bench servlet-skewed20 scripts/bench-servlet.sh "${SKEWED_ARGS[@]}" ${SCHEDULERS[@]+"${SCHEDULERS[@]}"}

((DRY == 0)) || exit 0
echo
if ((${#FAILED[@]})); then
	echo "failed: ${FAILED[*]} (see console.log in each, or <name>.log in bench/)"
	exit 1
fi
echo "all done. Publish: scripts/publish.sh bench/*-$STAMP"
