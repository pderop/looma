# `mpsc-scheduler`

The adapter of the JDK's MPSC scheduler, `io.github.pderop.looma.scheduler.mpsc`, for
`Carriers.mpsc(n)`. It reaches Looma through the SPI of `core` (`io.github.pderop.looma.spi`).
[`docs/schedulers.md`](../docs/schedulers.md#mpsc-the-jdks-mpsc-scheduler) says what `mpsc`
guarantees; this page says how it works.

- `MpscActorSchedulerProvider`: sets the JDK's properties, then checks that the JDK runs the MPSC
  scheduler. What the install does step by step: [`docs/mpsc-install.md`](../docs/mpsc-install.md).
- `MpscPool`: tells which carrier the current thread runs on, from its name.
- `MpscActorScheduler`: every thread of an actor is a plain virtual thread. The keep-alive is in
  the engine, not here: the thread of an idle actor waits for the next message, under both schedulers.

`affine(true)` and `pinned(true)` have no effect: the JDK decides where each thread runs.

## How the MPSC scheduler runs

Each carrier, `mpsc-carrier-<id>`, is one OS thread, with one queue and, on Linux, its own epoll.
Many threads may add to the queue.

```
a virtual thread has a home: the carrier its continuations go to
  started on a carrier          -> that carrier is its home
  started from another thread   -> the JDK picks a carrier
  woken on a carrier            -> that carrier becomes its home
  woken from another thread     -> back to its home
an idle carrier                 -> steals from another carrier's queue, and becomes the home
                                   of the thread it steals
```

Mailbox threads and offloaded threads follow the same rules.

A thread that blocks in the JDK outside the sockets (a pipe, a process) may run that part on an
offload pool thread, `mpsc-helper-<id>`, then come back to its home. The pool has at most
`maxPoolSize - parallelism` threads: none when `-Djdk.virtualThreadScheduler.maxPoolSize` equals
the carrier count.

**The loop of a carrier:**

```
carrier-0
  1. run the virtual threads of its queue
  2. epoll_wait(0): sockets ready?  -> unpark their virtual threads -> back to their queue
  3. nothing to do?  -> try to steal from another carrier's queue
                        still nothing -> epoll_wait(-1): sleep in its epoll
```

**A virtual thread of carrier-0 reads a socket with no data:**

```
VT-a on carrier-0: read()          -> no data
  -> the JDK registers the socket in carrier-0's epoll
  -> VT-a parks; carrier-0 runs the next virtual thread
data arrives
  -> carrier-0's epoll_wait returns the socket
  -> carrier-0 unparks VT-a -> back to VT-a's queue on carrier-0
```

**A virtual thread of carrier-0 writes to a full socket:**

```
VT-a on carrier-0: write()         -> the send buffer is full
  -> the JDK registers the socket in the Write-Poller's epoll
  -> VT-a parks
the peer reads, the socket has room
  -> the Write-Poller unparks VT-a -> back to VT-a's queue on carrier-0
  -> if carrier-0 sleeps in its epoll, the Write-Poller wakes it
```

A `write()` that fits in the send buffer does not park.

| Who waits | To read | To write |
|---|---|---|
| a virtual thread on an MPSC carrier | the epoll of its carrier | `Write-Poller` |
| any other thread | `Read-Poller` | `Write-Poller` |

The scheduler never sees the bytes: it sees only threads that park and threads that are unparked.

## The JDK

The MPSC scheduler exists only in the JDK of
[openjdk/loom pull request 227](https://github.com/openjdk/loom/pull/227), on the
[`fibers` branch of `openjdk/loom`](https://github.com/openjdk/loom/tree/fibers). Looma calls the
JDK `mpsc-scheduler`, after the branch of the JDK sources that has it.

The build is at a fixed commit, named in step 3 below and in CI's
[`build.yml`](../.github/workflows/build.yml), nowhere else. A new commit changes these two places;
the build name stays.

There is no binary. This module compiles at `release=28`, without `--enable-preview`. The root
`pom.xml`'s `loom-jdk` profile adds it to the build on a JDK 28 or newer.

Building it takes about 15 minutes on 16 cores, and about 3 GB of disk.

**1. The tools.** On Ubuntu or Debian:

```sh
sudo apt-get install -y autoconf make zip unzip file gcc g++ \
  libasound2-dev libcups2-dev libfontconfig1-dev \
  libx11-dev libxext-dev libxrender-dev libxrandr-dev libxtst-dev libxt-dev
```

On macOS: the Xcode command line tools (`xcode-select --install`) and `autoconf`
(`brew install autoconf`).

**2. A boot JDK**, a JDK 27 or 28. The Loom build of builds.shipilev.net is one; CI uses it:

```sh
mkdir -p "$HOME/boot-jdk"
curl -fsSL https://builds.shipilev.net/openjdk-jdk-loom/openjdk-jdk-loom-linux-x86_64-server.tar.xz \
  | tar -xJ -C "$HOME/boot-jdk" --strip-components=1
```

Other systems have their tarball next to this one on builds.shipilev.net.

**3. The sources**, at the commit of the build, in a folder of its own:

```sh
BUILD=mpsc-scheduler SHA=425482c189d8274e1696685c09c067fe0abbbc46
mkdir -p "$HOME/openjdk-loom-$BUILD" && cd "$HOME/openjdk-loom-$BUILD"
curl -fsSL "https://github.com/franz1981/loom/archive/$SHA.tar.gz" | tar -xz --strip-components=1
```

**4. The build.** On Linux:

```sh
bash configure --with-boot-jdk="$HOME/boot-jdk" --disable-warnings-as-errors \
  --with-native-debug-symbols=none --with-version-opt="$BUILD-${SHA:0:7}"
make images
```

On macOS, `configure` also needs the Metal compiler, which recent Xcode versions no longer ship.
Looma needs no graphics, so two stub scripts are enough:

```sh
mkdir -p "$HOME/.metal-stubs"
cat > "$HOME/.metal-stubs/metal" <<'STUB'
#!/bin/bash
# No Metal toolchain: writes an empty output file, so that the build goes on.
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && { mkdir -p "$(dirname "$out")"; : > "$out"; }
exit 0
STUB
cp "$HOME/.metal-stubs/metal" "$HOME/.metal-stubs/metallib"
chmod +x "$HOME/.metal-stubs/metal" "$HOME/.metal-stubs/metallib"

bash configure --with-boot-jdk="$HOME/boot-jdk" --disable-warnings-as-errors \
  --with-native-debug-symbols=none --with-version-opt="$BUILD-${SHA:0:7}" \
  METAL="$HOME/.metal-stubs/metal" METALLIB="$HOME/.metal-stubs/metallib"
make images
```

`--with-version-opt` makes `java -version` name the build and its commit (`28-internal-mpsc-scheduler-<commit>`);
the benchmark's `summary.md` copies that line. `scripts/publish.sh` names the folder of the results
after the build, without the commit.

**5. SDKMAN.** Register the image under the name `.sdkmanrc` expects. It is in
`build/<os>-<arch>-server-release/images/jdk`, for example `linux-x86_64` or `macosx-aarch64`.
SDKMAN only links to that folder: keep it.

```sh
sdk install java 28-loom-mpsc-scheduler "$HOME/openjdk-loom-mpsc-scheduler/build/linux-x86_64-server-release/images/jdk"
sdk env                                            # in this project
java -version                                      # ... (build 28-internal-mpsc-scheduler-<commit>)
javap 'java.lang.MpscVirtualThreadScheduler'       # no error: this is a JDK of the pull request
```

## Running Looma on it

It needs the `looma-mpsc-scheduler` jar on the classpath, next to `looma-core`. Build Looma once,
from the project root:

```sh
sdk env                 # reads .sdkmanrc
mvn clean install       # builds every module, runs every test
java -cp core/target/looma-core-1.0-SNAPSHOT.jar:mpsc-scheduler/target/looma-mpsc-scheduler-1.0-SNAPSHOT.jar:examples/target/classes \
     io.github.pderop.looma.examples.quickstart.QuickStart mpsc   # the quick start, on two mpsc carriers
```

The output, and how to read it: the [README](../README.md#on-the-mpsc-scheduler).

## Tests

The scheduler is set once per JVM, so `mvn -pl mpsc-scheduler -am test` runs two Surefire
executions. `core` runs the same contract suites on the builtin.

| Execution | Flags | Runs |
| --- | --- | --- |
| `default-test` | the MPSC scheduler, 4 carriers, stealing | the actor suites of `core`; `MpscDiscoveryTest`: the mailbox threads may move, no carrier is pinned; `MpscStealTest`: an idle carrier steals a thread from a busy one; `MpscTimerTest`: timers between two systems, and a stress of arms, cancels and deliveries through the queues |
| `install-test` | no scheduler flag, one JVM per class | `carriers(...)` installing `mpsc`, a later `build()` finding it, `affine(true)` and `pinned(true)` giving the same pool, another count or `builtin(n)` refused, and refusing to install once a virtual thread has run, or below a `maxPoolSize`. On Linux: no carrier loses a CPU |

Without `-am`, Maven takes `looma-core` from `~/.m2`, which may be older than the sources.
