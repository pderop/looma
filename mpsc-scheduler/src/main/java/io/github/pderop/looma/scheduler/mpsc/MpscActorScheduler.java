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

import java.util.OptionalInt;
import java.util.concurrent.ThreadFactory;

import io.github.pderop.looma.spi.ActorScheduler;

/**
 * The {@link ActorScheduler} view over the JDK's MPSC scheduler.
 *
 * <p>
 * Every thread of an actor is a plain virtual thread. The JDK decides where it
 * runs: on the carrier that starts or wakes it, unless an idle carrier steals
 * it. The index of a factory is ignored: the home carrier of an actor is only a
 * label, which picks its timer wheel.
 *
 * <p>
 * This class owns nothing: the carriers belong to the JDK. {@link #close()}
 * does nothing.
 */
final class MpscActorScheduler implements ActorScheduler {

	private final int count;

	private final ThreadFactory factory = Thread.ofVirtual().factory();

	MpscActorScheduler(int count) {
		this.count = count;
	}

	@Override
	public int carrierCount() {
		return count;
	}

	@Override
	public ThreadFactory vThreadFactory(int index) {
		return factory;
	}

	/**
	 * {@inheritDoc}
	 *
	 * <p>
	 * The carrier the calling thread runs on now. A thread can move.
	 */
	@Override
	public int currentCarrierId() {
		return MpscPool.currentCarrier();
	}

	/** Always empty: Looma does not pin the carriers. */
	@Override
	public OptionalInt pinnedCpu() {
		return OptionalInt.empty();
	}

	/** Always empty: Looma does not read the topology. */
	@Override
	public OptionalInt clusterOf(int index) {
		return OptionalInt.empty();
	}

	@Override
	public void close() {
		// Nothing to release: see the class javadoc.
	}
}
