# Installing the MPSC scheduler

`ActorSystem.builder().carriers(Carriers.mpsc(n)).build()` installs the JDK's MPSC scheduler, on
the calling thread (`main` below), before the JVM's first virtual thread. Looma pins no carrier:
the OS places them. `affine(true)` and `pinned(true)` have no effect.

## What the install does

```
main
  1. checks: not installed yet, no other scheduler, no -D flag that conflicts,
     no maxPoolSize below n
  2. set the properties: useMpsc, parallelism = n, mpscSteal
  3. start one virtual thread        -> the JDK starts its scheduler, and the carriers
                                     -> is it on an mpsc-carrier? no: undo 2, and fail
```

A second install in the same JVM asks for the same count, or fails. `Carriers.mpsc(n)`,
`Carriers.mpsc(n).affine(true)` and `Carriers.mpsc(n).pinned(true)` are the same pool.

## After the install

The carriers start at step 3, from `main`. The JDK starts its other threads when it first needs
them, from the thread that needs them:

| Thread | Does |
|---|---|
| `mpsc-carrier-<id>` | runs the virtual threads |
| `mpsc-helper-<id>` | runs the part of a virtual thread that blocks in the JDK outside the sockets; at most `maxPoolSize - n` of them, none when `maxPoolSize` is `n` |
| `VirtualThread-unblocker` | resumes a virtual thread blocked on a monitor |
| `Read-Poller` | waits for the reads of the virtual threads that are not on an MPSC carrier |
| `Write-Poller` | waits for the writes of every virtual thread |
| `VirtualThread-unparker` | wakes a virtual thread after `sleep`, `parkNanos` or `wait(timeout)` |

No thread is pinned, so each one may run on every CPU of the process.

## Why it is built this way

**Why start one virtual thread.** The JDK reads its scheduler properties once, when the first
virtual thread starts. Starting one at once makes the JDK pick its scheduler now, and tells
whether it picked the MPSC one.

**Why undo the properties on a failure.** A virtual thread that ran before the install already
chose the JDK's default scheduler. The properties would then lie about the scheduler.
