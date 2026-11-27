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

import java.util.ArrayList;
import java.util.List;

import org.junit.jupiter.api.Test;

class RampStepTest {

	@Test
	void aStepKeptUpWithRunsOnce() throws Exception {
		List<Integer> tries = new ArrayList<>();
		assertTrue(RampStep.run(1000, 0, retry -> tries.add(retry), RampStepTest::noTick));
		assertEquals(List.of(0), tries);
	}

	@Test
	void aMissedStepIsTriedAgainUntilKeptUpWith() throws Exception {
		List<Integer> tries = new ArrayList<>();
		assertTrue(RampStep.run(1000, 0, retry -> {
			tries.add(retry);
			return retry == 1;
		}, RampStepTest::noTick));
		assertEquals(List.of(0, 1), tries);
	}

	@Test
	void twoMissesEndTheStep() throws Exception {
		List<Integer> tries = new ArrayList<>();
		assertFalse(RampStep.run(1000, 0, retry -> {
			tries.add(retry);
			return false;
		}, RampStepTest::noTick));
		assertEquals(List.of(0, 1), tries);
	}

	@Test
	void theStepLineSaysTheTry() {
		assertEquals("step         310,000 req/s, 10s measured", RampStep.line(310_000, 10, 0));
		assertEquals("step         310,000 req/s, 10s measured, retry 1 of 1", RampStep.line(310_000, 10, 1));
	}

	private static void noTick() {
	}
}
