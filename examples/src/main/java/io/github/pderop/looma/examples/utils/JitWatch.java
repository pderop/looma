/*
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     https://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package io.github.pderop.looma.examples.utils;

import java.lang.management.CompilationMXBean;
import java.lang.management.ManagementFactory;
import java.util.Locale;
import java.util.concurrent.TimeUnit;

/**
 * Watches the JIT: the time it has spent compiling, read from
 * {@link CompilationMXBean}.
 *
 * <p>
 * {@link #awaitQuiet} ends a warm-up. Every 500 ms, it reads that time. The JIT
 * is quiet when the time grew by less than 20 ms over the last 2 s.
 *
 * <p>
 * Why: when the JIT throws away the compiled code of a hot method, every
 * carrier runs it slowly for a while, and the requests wait. A measure that
 * starts before the JIT is quiet can catch such a stall.
 */
public final class JitWatch {

	private static final long POLL_MILLIS = 500;

	/** The polls of the window: 2 s. */
	private static final int WINDOW_POLLS = 4;

	private static final long QUIET_MILLIS = 20;

	private JitWatch() {
	}

	/** A task run at each poll, on the waiting thread. */
	@FunctionalInterface
	public interface Tick {
		void run() throws InterruptedException;
	}

	/**
	 * The end of a wait. {@code compiledMillis} is the compile time of the last
	 * window, -1 when nothing was read. {@code windowMillis} is the length of that
	 * window: 2 s, less when the wait ended before four polls.
	 */
	public record Result(long waitedMillis, long compiledMillis, long windowMillis, boolean quiet) {

		/** The line of the console: label {@code jit}. */
		public String line() {
			if (compiledMillis < 0) {
				return "jit          not watched";
			}
			String window = windowMillis % 1000 == 0
					? Long.toString(windowMillis / 1000)
					: String.format(Locale.ROOT, "%.1f", windowMillis / 1e3);
			return String.format(Locale.ROOT,
					"jit          %s after %.1f s more: %d ms of compiling over the last %s s",
					quiet ? "quiet" : "still compiling, measured anyway,", waitedMillis / 1e3, compiledMillis, window);
		}
	}

	/**
	 * The time the JIT has spent compiling since the JVM started, in ms, or -1 when
	 * the JVM does not say it.
	 */
	public static long compiledMillis() {
		CompilationMXBean jit = ManagementFactory.getCompilationMXBean();
		return jit != null && jit.isCompilationTimeMonitoringSupported() ? jit.getTotalCompilationTime() : -1;
	}

	/**
	 * The compile time since {@code start}, a value of {@link #compiledMillis()},
	 * or -1 when the JVM does not say it.
	 */
	public static long compiledSince(long start) {
		long now = compiledMillis();
		return start < 0 || now < 0 ? -1 : now - start;
	}

	/**
	 * Waits until the JIT is quiet, at most {@code maxSeconds}. Runs {@code tick}
	 * at each poll. With 0, or when the JVM does not say its compile time, does not
	 * wait.
	 */
	public static Result awaitQuiet(int maxSeconds, Tick tick) throws InterruptedException {
		long first = compiledMillis();
		if (maxSeconds <= 0 || first < 0) {
			return new Result(0, -1, 0, false);
		}
		long start = System.nanoTime();
		long deadline = start + TimeUnit.SECONDS.toNanos(maxSeconds);
		// The compile time at each of the last polls.
		long[] seen = new long[WINDOW_POLLS + 1];
		seen[0] = first;
		for (int poll = 1;; poll++) {
			TimeUnit.MILLISECONDS.sleep(POLL_MILLIS);
			tick.run();
			long now = compiledMillis();
			seen[poll % seen.length] = now;
			long grew = now - seen[Math.max(0, poll - WINDOW_POLLS) % seen.length];
			long window = Math.min(poll, WINDOW_POLLS) * POLL_MILLIS;
			long waited = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - start);
			if (poll >= WINDOW_POLLS && grew < QUIET_MILLIS) {
				return new Result(waited, grew, window, true);
			}
			if (System.nanoTime() >= deadline) {
				return new Result(waited, grew, window, false);
			}
		}
	}
}
