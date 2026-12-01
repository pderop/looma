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

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.concurrent.atomic.AtomicInteger;

import org.junit.jupiter.api.Test;

class JitWatchTest {

	@Test
	void noWaitWithZero() throws InterruptedException {
		JitWatch.Result result = JitWatch.awaitQuiet(0, () -> {
		});
		assertFalse(result.quiet());
		assertEquals(0, result.waitedMillis());
		assertEquals("jit          not watched", result.line());
	}

	@Test
	void anIdleJitIsQuietAfterOneWindow() throws InterruptedException {
		AtomicInteger ticks = new AtomicInteger();
		JitWatch.Result result = JitWatch.awaitQuiet(30, ticks::incrementAndGet);
		// The test JVM may still compile a little: then it takes a few more polls.
		assertTrue(result.quiet(), result.line());
		assertTrue(result.waitedMillis() >= 2000, result.line());
		assertTrue(ticks.get() >= 4, "ticks " + ticks.get());
		assertTrue(result.line().startsWith("jit          quiet after "), result.line());
	}

	/** A wait that ends before four polls says the real length of its window. */
	@Test
	void aShortWaitSaysItsWindow() throws InterruptedException {
		JitWatch.Result result = JitWatch.awaitQuiet(1, () -> {
		});
		assertTrue(result.windowMillis() <= 1000, result.line());
		assertTrue(result.line().contains("over the last " + (result.windowMillis() == 1000 ? "1" : "0.5") + " s"),
				result.line());
	}
}
