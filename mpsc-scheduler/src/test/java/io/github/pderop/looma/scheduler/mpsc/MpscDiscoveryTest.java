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
package io.github.pderop.looma.scheduler.mpsc;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.concurrent.TimeUnit;

import org.junit.jupiter.api.Test;

import io.github.pderop.looma.ActorSystem;
import io.github.pderop.looma.spi.ActorScheduler;

/**
 * The scheduler found by discovery: its mailbox threads may move between
 * carriers, and no carrier is pinned.
 */
class MpscDiscoveryTest {

	@Test
	void mailboxThreadsMayMove() throws InterruptedException {
		ActorSystem system = ActorSystem.builder().build();
		try {
			ActorScheduler scheduler = system.scheduler();
			// The four carriers of the pom: the default scheduler would have one per CPU.
			assertEquals(4, scheduler.carrierCount());
			assertTrue(MpscPool.running(), "the JDK does not run the MPSC scheduler");
			assertFalse(scheduler.mailboxThreadsStayOnCarrier());
			assertTrue(scheduler.pinnedCpu().isEmpty());
		} finally {
			system.shutdown();
			assertTrue(system.awaitTermination(10, TimeUnit.SECONDS));
		}
	}
}
