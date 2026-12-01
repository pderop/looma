# User benchmark

```
date         2026-12-01 03:21:37 +0000
host         gabuzo-amd, Linux 7.0.0-43-generic
cpu model    AMD Ryzen 9 9950X 16-Core Processor
turbo        off
itmt on      no (amd_pstate prefcore: disabled)
java         OpenJDK Runtime Environment (build 28-internal-mpsc-scheduler-425482c)
server       CPUs 3-12, 8 backend connections per pool
spare        CPUs 2,18 (the probe)
clients      CPUs 0,1,16,17
backend      CPUs 13,14,15,29,30,31, 6 reactors
heap         2g, G1; the epsilon runs 12g, Epsilon
command      scripts/bench-user.sh --users-per-group 8000,200000 --depth 256 --rate 150000 --step 20000 --out bench/user-mpsc-scheduler-20261201-032137
```

## The runs

What the benchmark is: [benchmark-user.md](../../../benchmark-user.md).

150000 req/s. Each group has 8 backend connections.
The cases, by users per group:

- small: 8000 users per group, about 640 KiB per group.
- big: 200000 users per group, about 16 MiB per group.

Each scheduler ran 2 rounds in each case. A round: a measure at 150000 req/s, at depth 256, and at depth 0 for small only (r<n>), then a ramp (r<n>-ramp).
Round 1 also has, between the two: a run with perf c2c, one with perf stat, one with perf record for the walk, and one with the Epsilon GC, at depth 256.
In a round, each of these goes through every scheduler before the next one starts. Each run is
a JVM of its own: 10 seconds of warm-up, then until the JIT is quiet (at most 60 s
more, the jit line of its console), then 20 seconds measured.

The ramp, at depth 256: after the warm-up, the rate starts at 150000 req/s and goes up by 20000 req/s at each step,
10 seconds measured, until a step is
not kept up with. Between two steps the clients go on sending, unmeasured: 2
seconds for the late answers, then 3 seconds to go up to the next rate.

- Open loop: the clients send at a fixed rate. A latency is from the planned send time of a
  request to its answer. cpu µs/req is the server's: the process minus the clients.
- Each carrier has a core to itself: the script refuses two carrier CPUs on one core.
- The schedulers: mpsc, jdk.
- The clients are pinned to their own CPUs.
- The JDK's poller mode is not set. On Linux, the JDK then uses mode 4 under the MPSC scheduler (one epoll per carrier), and mode 2 under jdk (pollers that run as virtual threads).
- Heap: -Xms2g -Xmx2g -XX:+AlwaysPreTouch, G1, and a GC log per run. The epsilon run:
  -XX:+UseEpsilonGC -Xms12g -Xmx12g -XX:+AlwaysPreTouch. Epsilon frees nothing, so no GC runs:
  each allocation takes new memory.
- The c2c, stat and walk runs count during the measure, minus 3 seconds at each end. The c2c run
  also counts the live StackChunks (GC.class_histogram), during the warm-up and after the measure.
  The walk run keeps UserGroupActor.walk out of line. The full report of each c2c run is in
  <case>-c2c-<scheduler>.txt, of each walk run in <case>-walk-<scheduler>.txt, the files of every
  run in runs/.

## At a glance

| scheduler | small, cpu µs/req | small, max req/s | small, max req/s with p99 < 1 ms | big, cpu µs/req | big, max req/s | big, max req/s with p99 < 1 ms |
|---|---|---|---|---|---|---|
| mpsc | 29.98 | 890k/890k | 810k/810k | 64.16 | 190k/190k | none/none |
| jdk | 44.27 | 730k/690k | 530k/510k | 64.40 | 190k/190k | none/none |

cpu µs/req at depth 256, the mean of r1 and r2, as in In short.
max req/s: the highest rate kept up with by the ramp of each round at depth 256, r1/r2 ...: the
`ramp kept up with` line of its console, as in The ramp.
max req/s with p99 < 1 ms: a rate with an acceptable latency. In each ramp run, from the first step
up, the last step kept up with before the first step whose p99 is above 1 ms: the `latency`
lines of its console, step by step. none: the p99 of the first step is already above.

### The schedulers

- mpsc: the JDK's MPSC scheduler (`Carriers.mpsc(n)`). The JDK decides where each thread runs:
  on the carrier that starts or wakes it, unless an idle carrier steals it.
- jdk: the JDK's default scheduler, **a ForkJoinPool** (`Carriers.builtin(n)`).

## In short

| case | scheduler | depth | cpu µs/req | cpu range | vs jdk | p50 µs | p99 µs | p99.9 µs | migrations | backend CPUs |
|---|---|---|---|---|---|---|---|---|---|---|
| small | mpsc | 256 | 29.98 | 29.91–30.04 | -32.3% | 38 | 86 | 118–126 | 39.7% | 0.80–0.81 |
| small | jdk | 256 | 44.27 | 44.15–44.38 |  | 41–42 | 90–94 | 2,359–2,365 | 61.5% | 0.78 |
| small | mpsc | 0 | 13.54 | 13.31–13.76 | -59.6% | 17 | 24–26 | 28–30 | 18.0% | 0.83–0.84 |
| small | jdk | 0 | 33.50 | 32.93–34.08 |  | 20–23 | 30 | 37–218 | 85.6% | 0.78–0.79 |
| big | mpsc | 256 | 64.16 | 63.69–64.63 | -0.4% | 253–305 | 1,416–1,536 | 4,645–6,508 | 6.1% | 0.75 |
| big | jdk | 256 | 64.40 | 64.13–64.67 |  | 630–848 | 4,682–9,232 | 11,133–25,182 | 4.8% | 0.71–0.73 |

```
vs jdk = cpu µs/req / cpu µs/req of jdk, same case and depth, - 1
```

From the console of each run, runs/<case>-<run>-<scheduler>-<depth>.out: cpu µs/req, the `cpu` line; latencies, the
`latency` line; migrations, the `migrations` line; backend CPUs, the `backend cpu` line: the CPU time of the
backend process, read from /proc, divided by the length of the measure. cpu µs/req and
migrations: the mean of r1 and r2. cpu range, backend CPUs and
latencies: the lowest and the highest of r1 and r2. vs jdk is empty when jdk is not a measurement.
When a run is not a measurement, its numbers are not in this table: the mean is that of the
other runs, named in parentheses after it, as (r2). The column note of Controls says which run
was left out.
Step by step: [Where the numbers come from](../../campaigns.md#where-the-numbers-come-from).

## Controls

| case | scheduler | depth | req/s | GCs | live StackChunks | note |
|---|---|---|---|---|---|---|
| small | mpsc | 256 | 149,999 | 6–7 | 21 → 22 |  |
| small | jdk | 256 | 149,999–150,000 | 6–7 | 49 → 48 |  |
| small | mpsc | 0 | 149,998–149,999 | 6 |  |  |
| small | jdk | 0 | 149,999 | 6–7 |  |  |
| big | mpsc | 256 | 149,997–150,000 | 7–8 | 50 → 24 |  |
| big | jdk | 256 | 149,949–150,004 | 7 | 438 → 48 |  |

From the files of each run, in runs/. req/s: the `throughput` line of its console. GCs: the Pause
lines of its GC log, less the full GCs of the StackChunk counts. live StackChunks: the
`stackchunks` line of the console of the c2c run, during the warm-up → after the measure. req/s and
GCs: the lowest and the highest of r1 and r2. A run is not a measurement when its console says it could not keep up
with its rate, its clients sent too late, or a GET failed.
Step by step: [Where the numbers come from](../../campaigns.md#where-the-numbers-come-from).

## perf stat

| case | scheduler | instructions/req | IPC | cycles per instruction | cycles/req | instructions | cycles | requests | note |
|---|---|---|---|---|---|---|---|---|---|
| small | mpsc | 65,312 | 0.53 | 1.87 | 122,078 | 137,154,766,428 | 256,364,257,572 | 2,100,000 |  |
| small | jdk | 122,448 | 0.68 | 1.46 | 179,169 | 257,140,365,347 | 376,254,092,272 | 2,100,000 |  |
| big | mpsc | 50,751 | 0.18 | 5.52 | 280,011 | 106,577,649,843 | 588,022,565,140 | 2,100,000 |  |
| big | jdk | 53,105 | 0.19 | 5.18 | 275,257 | 111,521,490,638 | 578,039,146,570 | 2,100,000 |  |

```
instructions/req       = instructions / requests
cycles/req             = cycles / requests
IPC                    = instructions / cycles
cycles per instruction = cycles / instructions = 1 / IPC
```

The stat run of each scheduler at depth 256. instructions and cycles: the counts of perf
stat, summed over the server's threads (every thread but client-*), in
runs/<case>-stat-<scheduler>.csv. requests: 150,000 req/s × 14 s, the window of perf stat.
Step by step: [Where the numbers come from](../../campaigns.md#where-the-numbers-come-from).

## perf c2c

| case | scheduler | migrations | other L3 | DRAM | Load Operations | Load Remote HITM | Load DRAM | note |
|---|---|---|---|---|---|---|---|---|
| small | mpsc | 43.7% | 3.14% | 0.37% | 43,179 | 1,357 | 158 |  |
| small | jdk | 62.4% | 2.88% | 0.19% | 42,251 | 1,218 | 79 |  |
| big | mpsc | 9.4% | 0.73% | 4.98% | 55,751 | 409 | 2,777 |  |
| big | jdk | 3.3% | 0.69% | 7.45% | 54,874 | 378 | 4,089 |  |

```
other L3 = Load Remote HITM / Load Operations
DRAM     = Load DRAM / Load Operations
```

The c2c run of each scheduler at depth 256. Load Operations, Load Remote HITM and Load DRAM
are copied from its report, <case>-c2c-<scheduler>.txt, block Trace Event Information:

- Load Operations: the memory loads that perf sampled.
- Load Remote HITM: among them, the loads that took their line from behind another L3,
  because a core there had modified it.
- Load DRAM: among them, the loads served by the memory (Load Local DRAM + Load Remote DRAM).

migrations: the `migrations` line of the console of the c2c run, runs/<case>-c2c-<scheduler>-256.out.
Step by step: [Where the numbers come from](../../campaigns.md#where-the-numbers-come-from).

## Walk

| case | scheduler | walk cycles/req | walk cycles | requests | note |
|---|---|---|---|---|---|
| small | mpsc | 71,817 | 150,815,864,185 | 2,100,000 |  |
| small | jdk | 70,954 | 149,003,860,685 | 2,100,000 |  |
| big | mpsc | 240,418 | 504,877,359,665 | 2,100,000 |  |
| big | jdk | 240,292 | 504,612,245,199 | 2,100,000 |  |

```
walk cycles/req = walk cycles / requests
```

The walk run of each scheduler, at depth 256: the same run, with UserGroupActor.walk kept out
of line (-XX:CompileCommand=dontinline), so that it has a name of its own. walk cycles: the
cycles that perf record gives to UserGroupActor.walk, the column Period of its report,
<case>-walk-<scheduler>.txt. It is only the walk: the scheduler and the kernel are not in it.
requests: 150,000 req/s × 14 s, the window of perf record.
Step by step: [Where the numbers come from](../../campaigns.md#where-the-numbers-come-from).

## Epsilon

| case | scheduler | cpu µs/req G1 | cpu µs/req Epsilon | difference | heap used | note |
|---|---|---|---|---|---|---|
| small | mpsc | 29.98 | 29.67 | -0.30 | 5,712 MiB |  |
| small | jdk | 44.27 | 43.44 | -0.83 | 6,762 MiB |  |
| big | mpsc | 64.16 | 65.83 | +1.67 | 5,678 MiB |  |
| big | jdk | 64.40 | 65.62 | +1.22 | 7,336 MiB |  |

```
difference = cpu µs/req Epsilon - cpu µs/req G1
```

The epsilon run of each scheduler, at depth 256: the same run with the Epsilon GC, which
frees nothing, so no GC runs. cpu µs/req G1: the mean of r1 and r2, as in In short. cpu µs/req Epsilon:
the `cpu` line of its console, runs/<case>-epsilon-<scheduler>-256.out. heap used: from its GC log
(.gc.log), the line of the heap at exit "space ... used [start, top, end)", top - start.
Step by step: [Where the numbers come from](../../campaigns.md#where-the-numbers-come-from).

## Carrier waits

| case | scheduler | depth | run | carriers | samples | samples waiting >= 20% | worst sample | wait ms per carrier | waits | perf sched |
|---|---|---|---|---|---|---|---|---|---|---|
| small | mpsc | 256 | r1 | 10 | 3170 | 13 | 57% | 54–214 | yes |  |
| small | mpsc | 256 | r1-ramp | 10 | 61030 | 116 | 53% | 405–1167 | yes |  |
| small | mpsc | 256 | r2 | 10 | 3170 | 8 | 36% | 44–108 | yes |  |
| small | mpsc | 256 | r2-ramp | 10 | 59641 | 96 | 53% | 461–931 | yes |  |
| small | jdk | 256 | r1 | 9 | 2853 | 7 | 51% | 1153–1300 | yes |  |
| small | jdk | 256 | r1-ramp | 9 | 43083 | 138 | 55% | 8569–9992 | yes |  |
| small | jdk | 256 | r2 | 9 | 2988 | 10 | 38% | 1147–1282 | yes |  |
| small | jdk | 256 | r2-ramp | 9 | 41661 | 97 | 53% | 8460–9040 | yes |  |
| small | mpsc | 0 | r1 | 10 | 3170 | 12 | 39% | 46–109 | yes |  |
| small | mpsc | 0 | r2 | 10 | 3170 | 0 | 6% | 8–49 | none |  |
| small | jdk | 0 | r1 | 9 | 2853 | 10 | 50% | 281–421 | yes |  |
| small | jdk | 0 | r2 | 9 | 2853 | 8 | 53% | 564–662 | yes |  |
| big | mpsc | 256 | r1 | 10 | 3220 | 31 | 55% | 120–299 | yes |  |
| big | mpsc | 256 | r1-ramp | 10 | 8190 | 37 | 53% | 133–378 | yes |  |
| big | mpsc | 256 | r2 | 10 | 3170 | 56 | 54% | 210–414 | yes |  |
| big | mpsc | 256 | r2-ramp | 10 | 8170 | 73 | 53% | 31–787 | yes |  |
| big | jdk | 256 | r1 | 9 | 2854 | 34 | 51% | 591–927 | yes |  |
| big | jdk | 256 | r1-ramp | 9 | 8604 | 104 | 52% | 1098–1511 | yes |  |
| big | jdk | 256 | r2 | 9 | 2862 | 69 | 54% | 680–967 | yes |  |
| big | jdk | 256 | r2-ramp | 9 | 7380 | 69 | 54% | 957–1581 | yes |  |

A carrier is a thread of the scheduler: mpsc-carrier-<n>, or a worker of the JDK's ForkJoinPool. Each of
the runs/<run>.schedstat.csv files has, every 100 ms, one line per carrier: the field wait_ns of
/proc/<pid>/task/<tid>/schedstat, the time that thread has waited for a CPU while ready to run, since it
started. A sample is one carrier over one interval between two reads: its wait is the growth of wait_ns,
as a share of the interval. Each line also has run_ns, the time that thread has run on a CPU: how busy
each carrier was. No table uses it yet.

- carriers: the carrier threads found. samples: the intervals counted, all carriers together, without the first of each carrier (the JVM is starting then).
- samples waiting >= 20%: the samples in which a carrier waited for a CPU for at least 20% of the
  interval. Two carriers sharing one CPU take turns, each waiting about half of the time: stacked
  carriers make such samples. worst sample: the highest share of one interval spent waiting.
- wait ms per carrier: over the whole run, the lowest and the highest total wait of a carrier.
- waits: yes when a sample waited. The run is then worth a second look with --perf-sched.
- perf sched: the files of a run made with --perf-sched: .latency, the delays of every thread; .waits, the
  times a carrier waited more than 1 ms, with the CPU it was on; .data, the recording, not published.
  A run with perf sched is not a measurement: its p99 is several times higher.
The measures and the ramps are sampled, over their warm-up too; the perf runs are not.
Step by step: [Where the numbers come from](../../campaigns.md#where-the-numbers-come-from).

## The ramp

| case | scheduler | run | retries | kept up with req/s | cpu µs/req | p99 µs | missed req/s | achieved req/s | p99 µs |
|---|---|---|---|---|---|---|---|---|---|
| small | mpsc | r1 | 2 | 890,000 | 11.16 | 5083.1 | 910,000 | 909,424 | 10215.4 |
| small | mpsc | r2 | 1 | 890,000 | 11.23 | 3184.6 | 910,000 | 909,930 | 9412.6 |
| small | jdk | r1 | 1 | 730,000 | 13.68 | 6836.2 | 750,000 | 749,943 | 8732.7 |
| small | jdk | r2 | 2 | 690,000 | 14.48 | 7286.8 | 710,000 | 709,928 | 8167.4 |
| big | mpsc | r1 | 1 | 190,000 | 52.59 | 4485.1 | 210,000 | 206,447 | 96141.3 |
| big | mpsc | r2 | 1 | 190,000 | 52.59 | 3563.5 | 210,000 | 207,594 | 86573.1 |
| big | jdk | r1 | 2 | 190,000 | 52.39 | 21692.4 | 210,000 | 202,924 | 42762.2 |
| big | jdk | r2 | 1 | 190,000 | 52.38 | 18841.6 | 210,000 | 208,186 | 43450.4 |

From the console of each ramp run, at depth 256, runs/<case>-r<n>-ramp-<scheduler>-256.out: from 150000 req/s,
20000 req/s more at each step, 10s measured, until a step is not kept up with.
Each step is one block of the console, from its `step` line. The console has every step.

- retries: the steps tried again, the `retry` lines of the console. A step not kept up with is tried
  again one time, once the JIT is quiet (its `jit` line); the table shows its last try.
- kept up with req/s: the last step kept up with, the `ramp kept up with` line. none: not even the first.
- cpu µs/req, p99 µs: at that step, the `cpu` and `latency` lines of its block.
- missed req/s: the next step, the first not kept up with: its block says it did not keep up, or that a GET got no answer.
  -: the ramp stopped at its last rate, with no step missed.
- achieved req/s, p99 µs: at that missed step, the `throughput` and `latency` lines of its block.
