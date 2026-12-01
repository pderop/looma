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

import java.util.concurrent.atomic.AtomicInteger;

/**
 * The JDK's MPSC carriers, as Looma sees them: which carrier a thread runs on,
 * and whether the JDK runs the MPSC scheduler at all.
 */
final class MpscPool {

	/** The name the JDK gives each MPSC carrier, followed by its id. */
	static final String CARRIER_PREFIX = "mpsc-carrier-";

	private MpscPool() {
	}

	/**
	 * Whether the current scheduler is the MPSC one. It starts a virtual thread: if
	 * none ran before, the JDK picks its scheduler now. It waits for that thread
	 * even if the caller is interrupted, then keeps the interrupt: the answer must
	 * be right once the JDK has picked.
	 */
	static boolean running() {
		AtomicInteger id = new AtomicInteger(-1);
		Thread probe;
		try {
			probe = Thread.ofVirtual().start(() -> id.set(currentCarrier()));
		} catch (RuntimeException e) {
			return false;
		}
		boolean interrupted = false;
		while (true) {
			try {
				probe.join();
				break;
			} catch (InterruptedException e) {
				interrupted = true;
			}
		}
		if (interrupted) {
			Thread.currentThread().interrupt();
		}
		return id.get() >= 0;
	}

	/**
	 * The id of the MPSC carrier the current thread runs on, or -1. Read from
	 * {@code toString()}, which ends with {@code @} and the carrier's name.
	 */
	static int currentCarrier() {
		Thread current = Thread.currentThread();
		if (!current.isVirtual()) {
			return -1;
		}
		String description = current.toString();
		int at = description.lastIndexOf('@');
		if (at < 0 || !description.startsWith(CARRIER_PREFIX, at + 1)) {
			return -1;
		}
		try {
			return Integer.parseInt(description.substring(at + 1 + CARRIER_PREFIX.length()));
		} catch (NumberFormatException e) {
			return -1;
		}
	}
}
