# Reads the tables of the summaries written by scripts/bench-user.sh and scripts/bench-servlet.sh.
# Sourced by scripts/publish.sh and scripts/charts.sh.

# cell <summary> <section> <column> <filters>: one cell of the first table under "## <section>",
# in the first row whose columns match <filters>, as "scheduler=jdk case=small". Empty if none.
cell() {
	[ -f "$1" ] || return 0
	awk -v sect="## $2" -v col="$3" -v filt="$4" '
		function trim(v) { gsub(/^ +| +$/, "", v); return v }
		/^## / { in_s = $0 == sect; state = 0; next }
		!in_s { next }
		/^\|/ {
			if (state == 2) next
			n = split($0, f, "|")
			if (state == 0) { state = 1; for (i = 2; i < n; i++) h[trim(f[i])] = i; next }
			if (trim(f[2]) ~ /^-+$/) next
			ok = col in h
			m = split(filt, F, " ")
			for (j = 1; j <= m; j++) { split(F[j], kv, "="); if (!(kv[1] in h) || trim(f[h[kv[1]]]) != kv[2]) ok = 0 }
			if (ok) { print trim(f[h[col]]); exit }
			next
		}
		state == 1 { state = 2 }' "$1"
}

# A carrier waited for a CPU for this share of a sample, in %: a wait (Carrier waits in the summaries).
WAIT_LIMIT=20

# waits_of <schedstat csv>: the wait of the carriers of one run, from the samples of schedstat_probe:
# "<carriers> <samples> <samples waiting> <worst %> <lowest wait ms> <highest wait ms>".
# A sample is one carrier over one interval between two reads, about 100 ms; its wait is the
# growth of wait_ns in it, as a share of the interval. A sample waits when that share reaches WAIT_LIMIT %.
# The first interval of each carrier is not counted: the JVM is starting then.
# The wait of a carrier, over the run, is the last wait_ns less the first.
waits_of() {
	awk -F, -v lim="$WAIT_LIMIT" '
		NR == 1 { next }
		{
			t = $2; ms = $1 + 0; w = $3 + 0
			if (t in lw) {
				dt = ms - lms[t]
				if (dt > 0 && ++seen[t] > 1) { pct = (w - lw[t]) / 1e6 / dt * 100; n++; if (pct >= lim) over++; if (pct > worst) worst = pct }
			} else first[t] = w
			lw[t] = w; lms[t] = ms
		}
		END {
			for (t in lw) { c++; v = (lw[t] - first[t]) / 1e6; if (c == 1 || v < lo) lo = v; if (c == 1 || v > hi) hi = v }
			printf "%d %d %d %.0f %.0f %.0f\n", c, n, over, worst, lo, hi
		}' "$1"
}
