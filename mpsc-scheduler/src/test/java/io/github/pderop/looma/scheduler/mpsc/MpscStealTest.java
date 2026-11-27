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

import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import io.github.pderop.looma.ActorRef;
import io.github.pderop.looma.ActorSystem;
import io.github.pderop.looma.Message;

/**
 * With stealing on, an idle carrier takes a thread that waits on a busy one.
 *
 * <p>
 * The carrier is the one the thread runs on, read from its name.
 */
class MpscStealTest {

	/**
	 * Offloads a thread, then keeps the carrier busy until the thread ran. Tells
	 * the carrier of the actor and the one of the thread.
	 */
	private record OffloadAndSpin(CompletableFuture<Integer> actorOn,
			CompletableFuture<Integer> ranOn) implements Message {
	}

	private ActorSystem system;

	@BeforeEach
	void setUp() {
		system = ActorSystem.builder().build();
	}

	@AfterEach
	void tearDown() throws InterruptedException {
		system.shutdown();
		assertTrue(system.awaitTermination(10, TimeUnit.SECONDS));
	}

	@Test
	void anOffloadedThreadCanBeStolen() throws Exception {
		ActorRef ref = system.spawn("busy", () -> (message, sender, context) -> {
			if (message instanceof OffloadAndSpin(CompletableFuture<Integer> actorOn, CompletableFuture<Integer> ranOn)) {
				actorOn.complete(MpscPool.currentCarrier());
				context.vThreadFactory().newThread(() -> ranOn.complete(MpscPool.currentCarrier())).start();
				// The actor never parks: only another carrier can run the thread.
				long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
				while (!ranOn.isDone() && System.nanoTime() < end) {
					Thread.onSpinWait();
				}
			}
		});
		CompletableFuture<Integer> actorOn = new CompletableFuture<>();
		CompletableFuture<Integer> ranOn = new CompletableFuture<>();

		ref.tell(new OffloadAndSpin(actorOn, ranOn));

		int carrier = ranOn.get(10, TimeUnit.SECONDS);
		assertTrue(actorOn.get(10, TimeUnit.SECONDS) >= 0, "the actor did not run on an MPSC carrier");
		assertTrue(carrier >= 0, "the offloaded thread did not run on an MPSC carrier");
		assertNotEquals(actorOn.get(10, TimeUnit.SECONDS), carrier, "the offloaded thread was not stolen");
	}
}
