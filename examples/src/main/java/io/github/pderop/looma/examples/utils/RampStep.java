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

import java.util.Locale;

/**
 * One step of a ramp, tried again when it is not kept up with.
 *
 * <p>
 * {@link #run} runs the step. When it is not kept up with, it prints a line
 * {@code retry}, waits until the JIT is quiet, and runs it again once, at the
 * same rate. The step counts by its last try. Two misses in a row end the ramp:
 * a short stall does not come back at once, the limit of the server does.
 *
 * <p>
 * Why: a short stall, such as the JIT throwing away the code of a hot method,
 * can make one try fail at a rate the server holds.
 */
public final class RampStep {

	/** The new tries of one step. */
	public static final int RETRIES = 1;

	private RampStep() {
	}

	/**
	 * One try of the step: prints its {@code step} line and its report. Returns
	 * whether it was kept up with. {@code retry} is 0 for the first try.
	 */
	@FunctionalInterface
	public interface Try {
		boolean run(int retry) throws Exception;
	}

	/**
	 * Runs the step at {@code rate}. Before a new try, the rate stays until the JIT
	 * is quiet, for at most {@code jitWaitMaxSeconds} (see
	 * {@link JitWatch#awaitQuiet}), and {@code tick} runs at each poll. Returns
	 * whether the last try was kept up with.
	 */
	public static boolean run(long rate, int jitWaitMaxSeconds, Try step, JitWatch.Tick tick) throws Exception {
		for (int retry = 0;; retry++) {
			if (step.run(retry)) {
				return true;
			}
			if (retry == RETRIES) {
				return false;
			}
			System.out.println();
			System.out.printf(Locale.ROOT, "retry        %,d req/s, %d of %d: not kept up with%n", rate, retry + 1,
					RETRIES);
			System.out.println(JitWatch.awaitQuiet(jitWaitMaxSeconds, tick).line());
			System.out.println();
			System.out.flush();
		}
	}

	/** The {@code step} line of a try. */
	public static String line(long rate, int seconds, int retry) {
		return String.format(Locale.ROOT, "step         %,d req/s, %ds measured%s", rate, seconds,
				retry == 0 ? "" : String.format(Locale.ROOT, ", retry %d of %d", retry, RETRIES));
	}
}
