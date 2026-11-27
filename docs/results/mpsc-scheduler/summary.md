# Benchmarks, mpsc-scheduler

```
cpu model    AMD Ryzen 9 9950X 16-Core Processor
turbo        off
itmt on      no (amd_pstate prefcore: disabled)
server       CPUs 3-12, 8 backend connections per pool
spare        CPUs 2,18 (the probe)
clients      CPUs 0,1,16,17
backend      CPUs 13,14,15,29,30,31, 6 reactors
```

## The runs

| benchmark | date | java build | Linux kernel |
|---|---|---|---|
| [user](user/summary.md) | 2026-12-01 03:21:37 +0000 | 28-internal-mpsc-scheduler-425482c | 7.0.0-43-generic |
| [servlet](servlet/summary.md) | 2026-12-01 04:19:43 +0000 | 28-internal-mpsc-scheduler-425482c | 7.0.0-43-generic |
| [servlet-skewed](servlet-skewed/summary.md) | 2026-12-01 04:39:22 +0000 | 28-internal-mpsc-scheduler-425482c | 7.0.0-43-generic |

Each benchmark can be run alone: each row comes from the header of its summary, lines date, java
and host. The host: gabuzo-amd.

## At a glance

| scheduler | user small, cpu µs/req | user small, max req/s | user small, max req/s with p99 < 1 ms | user big, cpu µs/req | user big, max req/s | user big, max req/s with p99 < 1 ms | servlet, cpu µs/req | servlet, p99 µs | servlet, max req/s | servlet, max req/s with p99 < 1 ms |
|---|---|---|---|---|---|---|---|---|---|---|
| mpsc | 29.98 | 890k/890k | 810k/810k | 64.16 | 190k/190k | none/none | 44.70 | 81–84 | 370k/370k | 330k/330k |
| jdk | 44.27 | 730k/690k | 530k/510k | 64.40 | 190k/190k | none/none | 57.06 | 674–978 | 350k/330k | 270k/290k |

Each column is copied from the At a glance of [user/summary.md](user/summary.md) and [servlet/summary.md](servlet/summary.md), whose notes say how it is
computed. The date, the heap and the command of each benchmark are in the header of its summary, the rate in its section The runs.
servlet, p99 µs: the column p99 µs of the In short of servlet/summary.md.

## At a glance, skewed load

| scheduler | servlet, cpu µs/req | servlet, p99 µs | servlet, max req/s | servlet, max req/s with p99 < 1 ms |
|---|---|---|---|---|
| mpsc | 43.72 | 83–84 | 370k/390k | 310k/330k |
| jdk | 57.58 | 737–1,069 | 250k/250k | 230k/150k |

Each column is copied from the At a glance of [servlet-skewed/summary.md](servlet-skewed/summary.md), whose notes say how it is
computed. The date, the heap and the command of each benchmark are in the header of its summary, the rate in its section The runs.
servlet, p99 µs: the column p99 µs of the In short of servlet-skewed/summary.md.

## Carrier waits

| benchmark | case | scheduler | runs | samples waiting >= 20% | samples | worst sample |
|---|---|---|---|---|---|---|
| user | small, depth 256 | mpsc | 4 | 233 | 127011 | 57% |
| user | small, depth 256 | jdk | 4 | 252 | 90585 | 55% |
| user | small, depth 0 | mpsc | 2 | 12 | 6340 | 39% |
| user | small, depth 0 | jdk | 2 | 18 | 5706 | 53% |
| user | big, depth 256 | mpsc | 4 | 197 | 22750 | 55% |
| user | big, depth 256 | jdk | 4 | 276 | 21700 | 54% |
| servlet |  | mpsc | 4 | 58 | 49640 | 53% |
| servlet |  | jdk | 4 | 512 | 42921 | 67% |
| servlet-skewed |  | mpsc | 4 | 55 | 50420 | 54% |
| servlet-skewed |  | jdk | 4 | 316 | 29718 | 54% |

Each row adds up the runs, measures and ramps, of the section Carrier waits of the summary of its
benchmark, which says how a sample is counted: a carrier over 100 ms. samples waiting >= 20%: the
samples in which a carrier waited for a CPU for at least 20% of the interval, as when two
carriers share one CPU. worst sample: the highest share of one interval spent waiting.

### The schedulers

- mpsc: the JDK's MPSC scheduler (`Carriers.mpsc(n)`). The JDK decides where each thread runs:
  on the carrier that starts or wakes it, unless an idle carrier steals it.
- jdk: the JDK's default scheduler, **a ForkJoinPool** (`Carriers.builtin(n)`).
