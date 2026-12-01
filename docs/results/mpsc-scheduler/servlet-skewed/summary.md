# Servlet benchmark, skewed load

```
date         2026-12-01 04:39:22 +0000
host         gabuzo-amd, Linux 7.0.0-43-generic
cpu model    AMD Ryzen 9 9950X 16-Core Processor
turbo        off
itmt on      no (amd_pstate prefcore: disabled)
java         OpenJDK Runtime Environment (build 28-internal-mpsc-scheduler-425482c)
server       CPUs 3-12, 8 backend connections per pool
spare        CPUs 2,18 (the probe)
clients      CPUs 0,1,16,17
backend      CPUs 13,14,15,29,30,31, 6 reactors
heap         2g, G1; the backend 1g
command      scripts/bench-servlet.sh --hot-carrier 50 --containers 20 --rate 150000 --step 20000 --out bench/servlet-skewed20-mpsc-scheduler-20261201-032137
```

## The runs

What the benchmark is: [benchmark-servlet.md](../../../benchmark-servlet.md).

150000 req/s. 100000 sessions and 10000 products; a cart keeps up to 20 lines, a profile
up to 20 viewed products. Each request makes two backend calls: its fraud check, then its servlet's.
20 containers, 2 per carrier: container i starts on carrier i % 10.
A skewed load: the 2 containers placed on carrier 0 get 50% of the requests; the 18
others share the rest. The `skew` line of each console says it.
Each container has 8 backend connections, shared by its two servlets and its fraud detector: at most 160 backend calls at once. The backend is one JVM for all the runs, with 6 reactors,
warmed first by a throwaway JVM at 150000 req/s for 30 seconds (runs/servlet-backend-warmup-*.out).

Each scheduler ran 2 rounds. A round: a measure at 150000 req/s (r<n>), then a ramp (r<n>-ramp).
Round 1 also has, between the two: a run with perf c2c and one with perf stat.
In a round, each of these goes through every scheduler before the next one starts. Each run is
a JVM of its own: 10 seconds of warm-up, the rate going up from a tenth of 150000 req/s, then until the JIT is quiet (at most 60 s
more, the jit line of its console), then 20 seconds measured.

The ramp: after the warm-up, the rate starts at 150000 req/s and goes up by 20000 req/s at each step,
10 seconds measured, until a step is
not kept up with. Between two steps the clients go on sending, unmeasured: 2
seconds for the late answers, then 3 seconds to go up to the next rate.

- Open loop: the clients send at a fixed rate. A latency is from the planned send time of a
  request to its answer. cpu µs/req is the server's: the process minus the clients.
- Each carrier has a core to itself: the script refuses two carrier CPUs on one core.
- The schedulers: mpsc, jdk.
- The clients are pinned to their own CPUs.
- The JDK's poller mode is not set. On Linux, the JDK then uses mode 4 under the MPSC scheduler (one epoll per carrier), and mode 2 under jdk (pollers that run as virtual threads).
- Heap: the server -Xms2g -Xmx2g, the backend -Xms1g -Xmx1g, both -XX:+AlwaysPreTouch and G1. A GC
  log per JVM, in runs/.
- The c2c and stat runs count during the measure, minus 3 seconds at each end. The full report
  of each c2c run is in servlet-c2c-<scheduler>.txt, the files of every run in runs/.

## At a glance

| scheduler | servlet, cpu µs/req | servlet, max req/s | servlet, max req/s with p99 < 1 ms |
|---|---|---|---|
| mpsc | 43.72 | 370k/390k | 310k/330k |
| jdk | 57.58 | 250k/250k | 230k/150k |

cpu µs/req, the mean of r1 and r2, as in In short.
max req/s: the highest rate kept up with by the ramp of each round, r1/r2 ...: the
`ramp kept up with` line of its console, as in The ramp.
max req/s with p99 < 1 ms: a rate with an acceptable latency. In each ramp run, from the first step
up, the last step kept up with before the first step whose p99 is above 1 ms: the `latency`
lines of its console, step by step. none: the p99 of the first step is already above.

### The schedulers

- mpsc: the JDK's MPSC scheduler (`Carriers.mpsc(n)`). The JDK decides where each thread runs:
  on the carrier that starts or wakes it, unless an idle carrier steals it.
- jdk: the JDK's default scheduler, **a ForkJoinPool** (`Carriers.builtin(n)`).

## In short

| scheduler | cpu µs/req | cpu range | vs jdk | p50 µs | p99 µs | p99.9 µs | migrations | backend CPUs |
|---|---|---|---|---|---|---|---|---|
| mpsc | 43.72 | 43.53–43.91 | -24.1% | 52–53 | 83–84 | 4,090–4,526 | 70.8% | 1.75–1.76 |
| jdk | 57.58 | 57.37–57.80 |  | 63–65 | 737–1,069 | 5,398–5,480 | 68.1% | 1.68–1.69 |

```
vs jdk = cpu µs/req / cpu µs/req of jdk, same rate, - 1
```

From the console of each run, runs/servlet-<run>-<scheduler>.out: cpu µs/req, the `cpu` line; latencies, the
`latency` line; migrations, the `migrations` line, the fraud detectors only; backend CPUs, the
`backend cpu` line: the CPU time of the backend process, read from /proc, divided by the length of
the measure. cpu µs/req and migrations: the mean of r1 and r2. cpu range, backend CPUs and
latencies: the lowest and the highest of r1 and r2. vs jdk is empty when jdk is not a measurement.
When a run is not a measurement, its numbers are not in this table: the mean is that of the
other runs, named in parentheses after it, as (r2). The column note of Controls says which run
was left out.
Step by step: [Where the numbers come from](../../campaigns.md#where-the-numbers-come-from).

## Controls

| scheduler | req/s | GCs | note |
|---|---|---|---|
| mpsc | 149,978 | 11 |  |
| jdk | 149,964–149,978 | 13–15 |  |

From the files of each run, in runs/. req/s: the `throughput` line of its console. GCs: the Pause
lines of its GC log. req/s and GCs: the lowest and the highest of r1 and r2. A run is not a measurement when its console
says it could not keep up with its rate, some requests got no 200, or its clients sent too
late.
Step by step: [Where the numbers come from](../../campaigns.md#where-the-numbers-come-from).

## perf stat

| scheduler | instructions/req | IPC | cycles per instruction | cycles/req | instructions | cycles | requests | note |
|---|---|---|---|---|---|---|---|---|
| mpsc | 244,075 | 1.39 | 0.72 | 176,214 | 512,557,421,186 | 370,048,404,369 | 2,100,000 |  |
| jdk | 295,509 | 1.25 | 0.80 | 236,534 | 620,568,913,853 | 496,721,944,872 | 2,100,000 |  |

```
instructions/req       = instructions / requests
cycles/req             = cycles / requests
IPC                    = instructions / cycles
cycles per instruction = cycles / instructions = 1 / IPC
```

The stat run of each scheduler. instructions and cycles: the counts of perf
stat, summed over the server's threads (every thread but client-*), in
runs/servlet-stat-<scheduler>.csv. requests: 150,000 req/s × 14 s, the window of perf stat.
Step by step: [Where the numbers come from](../../campaigns.md#where-the-numbers-come-from).

## perf c2c

| scheduler | other L3 | DRAM | Load Operations | Load Remote HITM | Load DRAM | note |
|---|---|---|---|---|---|---|
| mpsc | 1.97% | 0.38% | 37,207 | 734 | 143 |  |
| jdk | 2.10% | 0.31% | 45,126 | 946 | 141 |  |

```
other L3 = Load Remote HITM / Load Operations
DRAM     = Load DRAM / Load Operations
```

The c2c run of each scheduler. Load Operations, Load Remote HITM and Load DRAM
are copied from its report, servlet-c2c-<scheduler>.txt, block Trace Event Information:

- Load Operations: the memory loads that perf sampled.
- Load Remote HITM: among them, the loads that took their line from behind another L3,
  because a core there had modified it.
- Load DRAM: among them, the loads served by the memory (Load Local DRAM + Load Remote DRAM).
Step by step: [Where the numbers come from](../../campaigns.md#where-the-numbers-come-from).

## Carrier waits

| scheduler | run | carriers | samples | samples waiting >= 20% | worst sample | wait ms per carrier | waits | perf sched |
|---|---|---|---|---|---|---|---|---|
| mpsc | r1 | 12 | 3150 | 0 | 4% | 0–60 | none |  |
| mpsc | r1-ramp | 10 | 21330 | 25 | 52% | 215–468 | yes |  |
| mpsc | r2 | 11 | 3150 | 0 | 5% | 0–63 | none |  |
| mpsc | r2-ramp | 10 | 22790 | 30 | 54% | 315–527 | yes |  |
| jdk | r1 | 9 | 3051 | 0 | 13% | 1729–1878 | none |  |
| jdk | r1-ramp | 9 | 12510 | 153 | 53% | 5296–6477 | yes |  |
| jdk | r2 | 9 | 2835 | 0 | 13% | 1594–1725 | none |  |
| jdk | r2-ramp | 9 | 11322 | 163 | 54% | 5043–5598 | yes |  |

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

| scheduler | run | retries | kept up with req/s | cpu µs/req | p99 µs | missed req/s | achieved req/s | p99 µs |
|---|---|---|---|---|---|---|---|---|
| mpsc | r1 | 1 | 370,000 | 27.00 | 2912.3 | 390,000 | 389,927 | 20807.7 |
| mpsc | r2 | 1 | 390,000 | 25.56 | 8097.8 | 410,000 | 408,373 | 24182.8 |
| jdk | r1 | 2 | 250,000 | 39.55 | 2234.4 | 270,000 | 265,895 | 59736.1 |
| jdk | r2 | 1 | 250,000 | 39.62 | 472.3 | 270,000 | 268,618 | 57999.4 |

From the console of each ramp run, runs/servlet-r<n>-ramp-<scheduler>.out: from 150000 req/s,
20000 req/s more at each step, 10s measured, until a step is not kept up with.
Each step is one block of the console, from its `step` line. The console has every step.

- retries: the steps tried again, the `retry` lines of the console. A step not kept up with is tried
  again one time, once the JIT is quiet (its `jit` line); the table shows its last try.
- kept up with req/s: the last step kept up with, the `ramp kept up with` line. none: not even the first.
- cpu µs/req, p99 µs: at that step, the `cpu` and `latency` lines of its block.
- missed req/s: the next step, the first not kept up with: its block says it did not keep up.
  -: the ramp stopped at its last rate, with no step missed.
- achieved req/s, p99 µs: at that missed step, the `throughput` and `latency` lines of its block.
