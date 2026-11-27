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

import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.ThreadLocalRandom;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicIntegerArray;
import java.util.stream.IntStream;

import org.junit.jupiter.api.Test;

import io.github.pderop.looma.ActorRef;
import io.github.pderop.looma.ActorSystem;
import io.github.pderop.looma.Message;
import io.github.pderop.looma.Placement;
import io.github.pderop.looma.SpawnOptions;
import io.github.pderop.looma.TimerTest;
import io.github.pderop.looma.impl.TimerProbe;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Runs the shared {@link TimerTest} suite against the MPSC scheduler, chosen by
 * the flags of the {@code default-test} execution (see
 * {@code mpsc-scheduler/pom.xml}).
 */
class MpscTimerTest extends TimerTest {

	@Override
	protected ActorSystem.Builder newBuilder() {
		return ActorSystem.builder();
	}

	@Override
	protected int pendingTimers() {
		return TimerProbe.pendingTimers(system());
	}

	/**
	 * Two systems in one JVM. An actor of the first one, whose wheel runs, arms a
	 * timer on a pool of the second one: the timer goes to a wheel of the second
	 * system, never into a wheel of the first.
	 */
	@Test
	void aPoolTimerOfAnotherSystemStaysInThatSystem() throws Exception {
		startWheelOfCarrierZero();
		ActorSystem other = ActorSystem.builder().build();
		try {
			ActorRef pool = other.spawn("pool", () -> (message, sender, context) -> {
			}, SpawnOptions.pooled(2));
			CompletableFuture<Integer> ownAfterArm = new CompletableFuture<>();
			ActorRef caller = system().spawn("caller", () -> (message, sender, context) -> {
				pool.tell(new Ping(), 30, TimeUnit.SECONDS);
				ownAfterArm.complete(TimerProbe.pendingTimers(system()));
			}, SpawnOptions.placedOn(Placement.carrier(0)));
			caller.tell(new Ping());

			assertEquals(0, ownAfterArm.get(10, TimeUnit.SECONDS));
			waitUntil(() -> TimerProbe.pendingTimers(other) == 1);
		} finally {
			other.shutdown();
			other.awaitTermination(10, TimeUnit.SECONDS);
		}
	}

	/**
	 * Actors arm and cancel delayed tells to themselves and to a peer, while the
	 * wheels fire. Each batch of arms is one mailbox thread: an actor asks for its
	 * next batch with a delayed tell. At the end no timer is left, no cancelled
	 * timer was delivered, every other timer was delivered exactly once, and no
	 * mailbox thread bound a wheel: every arm went through a queue.
	 */
	@Test
	void timersAreDeliveredOnceThroughTheQueues() throws Exception {
		ActorSystem stressed = ActorSystem.builder().timerTick(Duration.ofMillis(2)).build();
		try {
			runStress(stressed);
		} finally {
			stressed.shutdown();
			assertTrue(stressed.awaitTermination(10, TimeUnit.SECONDS));
		}
	}

	private static final int ACTORS = 8;

	private static final int ARMS_PER_KICK = 50;

	private static final long RUN_MILLIS = 1_500;

	private static final int MAX_TIMERS = 2_000_000;

	private void runStress(ActorSystem stressed) throws Exception {
		AtomicInteger nextId = new AtomicInteger();
		// 1 when cancel returned true for the timer.
		AtomicIntegerArray cancelled = new AtomicIntegerArray(MAX_TIMERS);
		AtomicIntegerArray deliveries = new AtomicIntegerArray(MAX_TIMERS);
		AtomicInteger boundBatches = new AtomicInteger();
		CountDownLatch finished = new CountDownLatch(ACTORS);
		long endNanos = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(RUN_MILLIS);

		List<ActorRef> actors = new ArrayList<>();
		for (int i = 0; i < ACTORS; i++) {
			int peer = (i + 1) % ACTORS;
			actors.add(stressed.spawn("a-" + i, () -> (message, sender, context) -> {
				if (message instanceof Tag tag) {
					deliveries.incrementAndGet(tag.id());
					return;
				}
				if (TimerProbe.mailboxThreadBindsItsCarrier(context)) {
					boundBatches.incrementAndGet();
				}
				ThreadLocalRandom random = ThreadLocalRandom.current();
				for (int k = 0; k < ARMS_PER_KICK; k++) {
					ActorRef target = k % 2 == 0 ? context.self() : actors.get(peer);
					int id = nextId.getAndIncrement();
					ScheduledFuture<?> timer = target.tell(new Tag(id), random.nextInt(0, 20), TimeUnit.MILLISECONDS);
					if (random.nextInt(3) != 0 && timer.cancel(false)) {
						cancelled.set(id, 1);
					}
				}
				if (System.nanoTime() < endNanos && nextId.get() < MAX_TIMERS - ACTORS * ARMS_PER_KICK) {
					context.self().tell(new Kick(), 0, TimeUnit.MILLISECONDS);
				} else {
					finished.countDown();
				}
			}));
		}
		actors.forEach(ref -> ref.tell(new Kick()));

		assertTrue(finished.await(30, TimeUnit.SECONDS), "actors did not finish arming");
		int armed = Math.min(nextId.get(), MAX_TIMERS);
		int expected = IntStream.range(0, armed).map(id -> 1 - cancelled.get(id)).sum();
		assertTrue(expected > 0, "no timer was left to fire");

		long giveUp = System.nanoTime() + TimeUnit.SECONDS.toNanos(10);
		while (System.nanoTime() < giveUp && (IntStream.range(0, armed).map(deliveries::get).sum() < expected
				|| TimerProbe.pendingTimers(stressed) != 0)) {
			Thread.sleep(10);
		}

		assertEquals(0, boundBatches.get(), "a mailbox thread bound a wheel");
		assertEquals(0, TimerProbe.pendingTimers(stressed), "timers left in the wheels");
		for (int id = 0; id < armed; id++) {
			int wanted = 1 - cancelled.get(id);
			assertEquals(wanted, deliveries.get(id),
					(wanted == 0 ? "cancelled timer delivered, id " : "timer not delivered once, id ") + id);
		}
	}

	/**
	 * Starts the wheel of carrier 0 with one timer, and waits until it is sent: an
	 * actor spawned there afterwards binds that wheel in each mailbox thread.
	 */
	private void startWheelOfCarrierZero() throws Exception {
		CompletableFuture<Void> fired = new CompletableFuture<>();
		ActorRef warm = system().spawn("warm", () -> (message, sender, context) -> fired.complete(null),
				SpawnOptions.placedOn(Placement.carrier(0)));
		warm.tell(new Ping(), 1, TimeUnit.MILLISECONDS);
		fired.get(10, TimeUnit.SECONDS);
	}

	private record Ping() implements Message {
	}

	private record Kick() implements Message {
	}

	private record Tag(int id) implements Message {
	}
}
