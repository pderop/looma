# The schedulers

One actor engine, two JDK schedulers: the MPSC scheduler and the JDK's default one. The scheduler
picks the carrier of each virtual thread, so of each actor's
[mailbox thread](api.md#2-writing-an-actor).

| In code | Benchmark name | An actor moves | An idle carrier steals |
| --- | --- | --- | --- |
| `Carriers.mpsc(n)` | `mpsc` | may, see below | anything |
| `Carriers.builtin(n)` | `jdk` | may, each time its mailbox thread is woken | anything |

- `mpsc`: the MPSC scheduler of [openjdk/loom pull request 227](https://github.com/openjdk/loom/pull/227).
  `affine(true)` and `pinned(true)` are kept in the API, but have no effect.
- `builtin`: the JDK's default scheduler, a `ForkJoinPool`.
- Offloaded threads: the threads an actor starts through `ActorContext.vThreadFactory()`.
- How an actor moves, under `mpsc`: the same thread is woken on the carrier it last ran on, or on
  its waker's ([keep-alive](#the-keep-alive)), and an idle carrier may take it.
- No carrier is pinned: the OS places them.
- The home carrier of an actor is a label under both: it picks its timer wheel, not where it runs
  ([placement](api.md#9-placement)).

## Choosing one

### In code

```java
ActorSystem system = ActorSystem.builder()
        .carriers(Carriers.mpsc(8))         // or Carriers.builtin(8)
        .build();
```

`build()` sets the JDK properties, then checks that they took:

| `Carriers` | Properties it sets |
| --- | --- |
| `mpsc(n)` | `jdk.virtualThreadScheduler.useMpsc=true`, `jdk.virtualThreadScheduler.mpscSteal=true`, `jdk.virtualThreadScheduler.parallelism=n`: see [Installing the MPSC scheduler](mpsc-install.md) |
| `builtin(n)` | `jdk.virtualThreadScheduler.parallelism=n` |

The JDK reads them once. So `build()` must run **before the JVM's first virtual thread**. It
throws `IllegalStateException` when:

- a virtual thread already ran;
- a property it sets already holds another value, from a `-D` flag;
- the command line already chooses a scheduler, with `-Djdk.virtualThreadScheduler.implClass` or
  `-Djdk.virtualThreadScheduler.useMpsc`;
- no provider: no `looma-mpsc-scheduler` on the classpath, or a JDK without the MPSC scheduler;
- `-Djdk.virtualThreadScheduler.maxPoolSize` is below `n`;
- an earlier system in this JVM uses another pool (the same pool is fine).

Not detected: `builtin(n)` after a virtual thread ran. The JDK keeps the size it already chose.

### As JVM flags

Without `carriers(...)`, the flags of the table above choose the scheduler, and `build()` finds it.
It runs as `mpsc(n)`, with `n` the JDK's `parallelism`. Looma reads no system property of its own.

### On the classpath

`mpsc` needs `looma-mpsc-scheduler` (built locally, like `looma-core`). Without it, discovery
falls back to the builtin, and `carriers(Carriers.mpsc(n))` throws. A provider that fails to link
(compiled for a newer JDK) is skipped.

```xml
<dependency>
    <groupId>io.github.pderop</groupId>
    <artifactId>looma-mpsc-scheduler</artifactId>
    <version>1.0-SNAPSHOT</version>
</dependency>
```

## `mpsc`: the JDK's MPSC scheduler

Each carrier, `mpsc-carrier-<id>`, has its own queue and, on Linux, its own epoll for reads:
[how it runs](../mpsc-scheduler/README.md#how-the-mpsc-scheduler-runs).

- Mailbox threads and offloaded threads are plain virtual threads. A thread starts on the carrier
  that starts it, and an idle carrier may take it.
- The install: [Installing the MPSC scheduler](mpsc-install.md).

## `builtin`: the JDK's default scheduler

- Mailbox threads and offloaded threads: plain `Thread.ofVirtual()`.
- Chosen by `carriers(Carriers.builtin(n))`, or when no flag chooses another scheduler. Refused when
  `useMpsc` is set.
- `carrierCount()` is 1: every actor's home carrier is 0, and `Placement.carrier(i)` with `i > 0`
  throws at spawn.

Placement, by default and by key: [`api.md`](api.md#9-placement).

## The keep-alive

The mailbox thread of an idle actor does not end. Under both schedulers, it yields once, then
parks until the next message, which wakes it. A message that comes during the yield needs no
wake. Where the woken thread runs: the table at the top of this page.

Each idle actor then keeps one parked thread, with its stack. Nothing limits their number yet.

## How a tell runs

The engine is in `io.github.pderop.looma.impl`, once, for both schedulers:

- **`ActorRuntime`** — what one system shares: the path registry, the roots, in-flight accounting,
  shutdown and termination, the queue factory.
- **`ActorCell`** — one actor: mailbox, mailbox thread, hierarchy, lifecycle hooks,
  supervision. It implements `ActorContext`.
- **`ActorRefImpl`** — the reference to a live cell; **`PromiseRef`** — the single-use reply
  channel an `ask` passes as `sender`; **`PoolRef`** — a round-robin fan-out over a pool's actors,
  with no mailbox of its own; `forKey` picks one of them by key.
- **`Envelope`** — one mailbox entry, a message or a lifecycle step.
- **`ActorSchedulers`** — discovery, and `carriers(...)`'s installation.

```
tell
  1. mailbox.offer(envelope)
  2. pending.getAndIncrement()   0 -> 1 ?  unpark(mailboxThread)
mailbox thread (started by start(), from the carrier's mailboxThreadFactory)
  runs one envelope per count, then awaitNextTell():
    yields once, then parks until the next tell; ends once the actor is stopped
```

```
do {
  do {
    if (state != STOPPED) {
      envelope = mailbox.poll();
      if (envelope != null) { runEnvelope; interrupted(); }
    }
  } while (pending.decrementAndGet() > 0);
  if (TERMINATING && !cascadeStarted && pending == 0) tryFinishDraining();
} while (awaitNextTell());       // true once a tell woke it; false once stopped: the thread ends
```

- One mailbox thread per actor, for its whole life: only the `tell` from 0 wakes it. An actor's
  fields need no lock.
- Idle actor: one parked thread, with its stack ([keep-alive](#the-keep-alive)).
- A mailbox thread never yields while its mailbox has envelopes. An actor whose mailbox never
  empties keeps its carrier; the others on it wait. Fairness is a non-goal.
- Offer, then count: a counted envelope is always there. A `tell` while the mailbox thread runs
  only counts.
- The count starts at 1, held by `start()`: a `tell` before `start()` waits for it. `preStart` is
  the first envelope, `runFinalStop` the last. A restart keeps the mailbox thread and the queue,
  with a new actor instance.

`shutdown()` and `awaitTermination` are in [`api.md`](api.md#10-stopping). The carriers are
JVM-wide daemon threads: no scheduler's `close()` stops anything.

### The wheel thread

Looma's [timers](api.md#5-timers) run on one wheel per carrier. Each wheel has its virtual thread,
`looma-timer-<carrier>`, started from `mailboxThreadFactory(carrier)` at the carrier's first timer.
Under `mpsc` that factory gives a plain virtual thread, which may run on any carrier. Under
`builtin` the system has one wheel.

```
wheel thread, each round
  drains the inbox and the cancelled queue, then fires the timers that are due
  parks when the wheel is empty; while it holds a timer, wakes at each tick
shutdown()
  cancels every pending timer, soon after, then ends; awaitTermination does not wait for it
```

Every arm and every cancel goes through the queues of a wheel:

```
ref.tell(msg, 50 ms)             ref's home carrier is 3
  from any thread                -> the inbox of wheel 3; the wheel thread moves it into its slot
  at the deadline                -> the wheel thread calls ref.tell(msg)

future.cancel(false)             -> the message is freed at once, then
                                    still in the inbox: dropped when the wheel thread drains it
                                    in the wheel: to the cancelled queue, removed at the next tick
```

A pool has no single home carrier: its timers go to a wheel chosen from the caller's thread id.

A scheduler whose mailbox threads never leave their carrier (`mailboxThreadsStayOnCarrier()`,
below) would let a mailbox thread arm and cancel in the wheel of its carrier with no queue. Neither
`mpsc` nor `builtin` is one today.

## The SPI

```java
public interface ActorScheduler extends AutoCloseable {
    int carrierCount();                          // builtin: 1 | mpsc: one per carrier
    ThreadFactory vThreadFactory(int i);         // the threads an actor offloads
    default ThreadFactory mailboxThreadFactory(int i) { return vThreadFactory(i); }   // its mailbox threads
    default boolean mailboxThreadsStayOnCarrier() { return false; }   // builtin and mpsc: false
    int currentCarrierId();                      // the calling thread's carrier; builtin: -1
    OptionalInt pinnedCpu();                     // builtin and mpsc: empty
    OptionalInt clusterOf(int i);                // builtin and mpsc: empty
    default ThreadFactory platformThreadFactory() { return Thread.ofPlatform().factory(); }
    void close();
    default boolean awaitClosed(long timeout, TimeUnit unit) throws InterruptedException { ... }
}
```

- `mailboxThreadsStayOnCarrier()`: true only if every thread from `mailboxThreadFactory(i)` runs on
  carrier i alone, one at a time, never stolen. It turns on the direct path of the timers.
- `ActorSchedulerProvider`: creates one, `isAvailable()`, can install itself for `Carriers.Mpsc`.
- A third-party scheduler: implement both, register the provider in
  `META-INF/services/io.github.pderop.looma.spi.ActorSchedulerProvider`.
- `ActorRuntime` wraps every factory, so each thread counts as in-flight work.
- **The MPSC queues**: `spi.MpscQueueFactory`, set with `ActorSystem.Builder.mpscQueueFactory(...)`.
  Default: `ConcurrentLinkedQueue`. At least MPSC, no limit, no blocking `poll`, and an `offer` and an
  `isEmpty` that order as volatile accesses do.

## Why keep a thread in place

An unparked virtual thread may run **anywhere**. An actor is its state, and under `builtin` its
mailbox thread is woken at every `tell` after an empty mailbox: each wake is a chance to move.

```
    ┌── ForkJoinPool worker 0 ─── CPU 0 ───────────────┐
    │  actor A drains its mailbox, runs onReceive      │
    │  A's state is now in CPU 0's L1d / L2,           │
    │  and dirty there                                 │
    └──────────────────────────────────────────────────┘

         mailbox empty → A's mailbox thread yields once, then parks. Every actor, all the time.
         a `tell` unparks it → it goes to the pool
                                │
                                ▼   any idle worker may take it

    ┌── ForkJoinPool worker 5 ─── CPU 5 ───────────────┐
    │  actor A resumes here                            │
    │  its lines are not in CPU 5's caches: each one   │
    │  comes back from L3, or from CPU 0 if dirty      │
    └──────────────────────────────────────────────────┘
```

Under `mpsc`, a woken thread goes back to the carrier it last ran on, unless another carrier wakes
it or steals it. Its state may still be in that core's caches. The
[user benchmark](benchmark-user.md) measures it with two sizes of state: one that fits a core's L2,
one that does not.
