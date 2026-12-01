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
package io.github.pderop.looma;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ThreadLocalRandom;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.locks.LockSupport;
import java.util.function.BooleanSupplier;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

/**
 * The mailbox thread of an actor: it waits for the next tell, a tell wakes it,
 * a stop or a shutdown ends it. Run by each scheduler: see
 * {@code JdkMailboxThreadTest} and {@code MpscMailboxThreadTest}.
 */
public abstract class MailboxThreadTest {

	/** A new system on the scheduler under test. */
	protected abstract ActorSystem newActorSystem();

	private record Go() implements Message {
	}

	private record Ping(int from, int seq) implements Message {
	}

	private ActorSystem system;

	@AfterEach
	void tearDown() throws InterruptedException {
		if (system != null) {
			system.shutdown();
			assertTrue(system.awaitTermination(10, TimeUnit.SECONDS));
		}
	}

	/** A ping-pong: each message of b finds its mailbox empty, and waits. */
	@Test
	void aPingPongKeepsTheSameMailboxThread() throws Exception {
		system = newActorSystem();
		int rounds = 10_000;
		Set<Thread> threadsOfB = ConcurrentHashMap.newKeySet();
		CompletableFuture<Void> done = new CompletableFuture<>();
		ActorRef b = system.spawn("b", () -> (message, sender, context) -> {
			threadsOfB.add(Thread.currentThread());
			sender.tell(message, context.self());
		});
		ActorRef a = system.spawn("a", () -> {
			int[] count = {0};
			return (message, sender, context) -> {
				if (++count[0] == rounds) {
					done.complete(null);
				} else {
					b.tell(message, context.self());
				}
			};
		});

		b.tell(new Go(), a);
		done.get(30, TimeUnit.SECONDS);

		assertEquals(1, threadsOfB.size(), threadsOfB.size() + " threads for " + rounds + " messages");
	}

	@Test
	void stoppingAnIdleActorEndsItsWaitingThread() throws Exception {
		system = newActorSystem();
		CompletableFuture<Thread> thread = new CompletableFuture<>();
		CountDownLatch stopped = new CountDownLatch(1);
		ActorRef ref = system.spawn("idle", () -> new Actor() {
			@Override
			public void onReceive(Message message, ActorRef sender, ActorContext context) {
				thread.complete(Thread.currentThread());
			}

			@Override
			public void postStop(ActorContext context) {
				stopped.countDown();
			}
		});
		ref.tell(new Go());
		Thread waiting = thread.get(10, TimeUnit.SECONDS);
		waitUntil(() -> waiting.getState() == Thread.State.WAITING);

		system.stop(ref);

		assertTrue(stopped.await(10, TimeUnit.SECONDS), "postStop did not run");
		assertTrue(waiting.join(Duration.ofSeconds(10)), "the waiting thread did not end");
	}

	@Test
	void shutdownEndsEveryWaitingThread() throws Exception {
		ActorSystem shut = newActorSystem();
		int actors = 100;
		Set<Thread> threads = ConcurrentHashMap.newKeySet();
		CountDownLatch received = new CountDownLatch(actors);
		for (int i = 0; i < actors; i++) {
			shut.spawn("a-" + i, () -> (message, sender, context) -> {
				threads.add(Thread.currentThread());
				received.countDown();
			}).tell(new Go());
		}
		assertTrue(received.await(10, TimeUnit.SECONDS));
		waitUntil(() -> threads.stream().allMatch(t -> t.getState() == Thread.State.WAITING || !t.isAlive()));

		shut.shutdown();

		assertTrue(shut.awaitTermination(10, TimeUnit.SECONDS), "the system did not terminate");
		for (Thread t : threads) {
			assertTrue(t.join(Duration.ofSeconds(10)), t + " did not end");
		}
	}

	/**
	 * Senders pause now and then, so the mailbox empties and the thread waits
	 * often: tells land during the yield, during the park, and once parked. Two
	 * messages never run at once, and the order of each sender is kept.
	 */
	@Test
	void manySendersNeverRunTwoMessagesAtOnce() throws Exception {
		system = newActorSystem();
		int senders = 8;
		int perSender = 20_000;
		AtomicInteger running = new AtomicInteger();
		AtomicInteger overlaps = new AtomicInteger();
		AtomicInteger outOfOrder = new AtomicInteger();
		CountDownLatch all = new CountDownLatch(senders * perSender);
		int[] next = new int[senders];
		ActorRef target = system.spawn("target", () -> (message, sender, context) -> {
			if (running.incrementAndGet() != 1) {
				overlaps.incrementAndGet();
			}
			Ping ping = (Ping) message;
			if (next[ping.from()] != ping.seq()) {
				outOfOrder.incrementAndGet();
			}
			next[ping.from()] = ping.seq() + 1;
			running.decrementAndGet();
			all.countDown();
		});

		List<Thread> threads = new ArrayList<>();
		for (int s = 0; s < senders; s++) {
			int from = s;
			threads.add(Thread.ofPlatform().start(() -> {
				for (int i = 0; i < perSender; i++) {
					target.tell(new Ping(from, i));
					if ((i & 63) == 0) {
						LockSupport.parkNanos(ThreadLocalRandom.current().nextInt(20_000));
					}
				}
			}));
		}
		for (Thread t : threads) {
			t.join();
		}

		assertTrue(all.await(60, TimeUnit.SECONDS), all.getCount() + " messages not run");
		assertEquals(0, overlaps.get(), "two messages ran at once");
		assertEquals(0, outOfOrder.get(), "a sender's order was not kept");
	}

	/** A restart keeps the actor's thread: the instance changes, not the thread. */
	@Test
	void aRestartKeepsTheMailboxThread() throws Exception {
		system = newActorSystem();
		Set<Thread> threads = ConcurrentHashMap.newKeySet();
		CompletableFuture<Void> second = new CompletableFuture<>();
		ActorRef ref = system.spawn("restarted", () -> new Actor() {
			@Override
			public SupervisionStrategy supervisorStrategy() {
				return cause -> Directive.RESTART;
			}

			@Override
			public void onReceive(Message message, ActorRef sender, ActorContext context) {
				threads.add(Thread.currentThread());
				if (message instanceof Ping ping && ping.seq() == 0) {
					throw new IllegalStateException("boom");
				}
				second.complete(null);
			}
		});

		ref.tell(new Ping(0, 0));
		ref.tell(new Ping(0, 1));

		second.get(10, TimeUnit.SECONDS);
		assertEquals(1, threads.size(), "the restart changed the mailbox thread");
	}

	/** A preStart that fails under STOP ends the thread. */
	@Test
	void aFailingPreStartEndsTheMailboxThread() throws Exception {
		system = newActorSystem();
		CompletableFuture<Thread> thread = new CompletableFuture<>();
		system.spawn("failing", () -> new Actor() {
			@Override
			public SupervisionStrategy supervisorStrategy() {
				return cause -> Directive.STOP;
			}

			@Override
			public void preStart(ActorContext context) {
				thread.complete(Thread.currentThread());
				throw new IllegalStateException("boom");
			}

			@Override
			public void onReceive(Message message, ActorRef sender, ActorContext context) {
			}
		});

		Thread mailbox = thread.get(10, TimeUnit.SECONDS);

		assertTrue(mailbox.join(Duration.ofSeconds(10)), "the mailbox thread did not end");
	}

	/**
	 * An interrupt while the thread waits does not end it, and the next tell runs.
	 */
	@Test
	void anInterruptWhileWaitingDoesNotLoseTheNextMessage() throws Exception {
		system = newActorSystem();
		CompletableFuture<Thread> first = new CompletableFuture<>();
		CompletableFuture<Thread> second = new CompletableFuture<>();
		ActorRef ref = system.spawn("interrupted", () -> (message, sender, context) -> {
			if (!first.isDone()) {
				first.complete(Thread.currentThread());
			} else {
				second.complete(Thread.currentThread());
			}
		});
		ref.tell(new Go());
		Thread waiting = first.get(10, TimeUnit.SECONDS);
		waitUntil(() -> waiting.getState() == Thread.State.WAITING);

		waiting.interrupt();
		Thread.sleep(50);
		ref.tell(new Go());

		assertEquals(waiting, second.get(10, TimeUnit.SECONDS), "the message ran on another thread");
	}

	/**
	 * Tells race with the stop. Whatever the order, the system terminates: no
	 * thread stays parked, and no message is counted as in flight for ever.
	 */
	@Test
	void tellsRacingWithAStopStillTerminate() throws Exception {
		for (int round = 0; round < 200; round++) {
			ActorSystem racing = newActorSystem();
			try {
				ActorRef ref = racing.spawn("racing", () -> (message, sender, context) -> {
				});
				Thread sender = Thread.ofPlatform().start(() -> {
					for (int i = 0; i < 50; i++) {
						ref.tell(new Go());
					}
				});
				racing.stop(ref);
				sender.join();
			} finally {
				racing.shutdown();
				assertTrue(racing.awaitTermination(10, TimeUnit.SECONDS), "round " + round + " did not terminate");
			}
		}
	}

	private static void waitUntil(BooleanSupplier condition) throws InterruptedException {
		long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(10);
		while (!condition.getAsBoolean()) {
			assertFalse(System.nanoTime() > end, "timed out");
			Thread.sleep(1);
		}
	}
}
