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

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import io.github.pderop.looma.Carriers;
import io.github.pderop.looma.spi.ActorScheduler;
import io.github.pderop.looma.spi.ActorSchedulerProvider;

/**
 * Publishes the JDK's MPSC scheduler (openjdk/loom pull request 227) to
 * {@code core}'s {@link ActorSchedulerProvider} discovery, and installs it for
 * {@link Carriers#mpsc(int)}. An install sets the JDK's scheduler properties.
 * {@code affine} and {@code pinned} have no effect: the JDK decides where each
 * thread runs.
 *
 * <p>
 * The MPSC scheduler is the JDK's builtin one when
 * {@code -Djdk.virtualThreadScheduler.useMpsc=true} is set. Like any scheduler
 * property, it is read once, before the first virtual thread.
 */
public final class MpscActorSchedulerProvider implements ActorSchedulerProvider {

	static final String USE_MPSC = "jdk.virtualThreadScheduler.useMpsc";

	static final String STEAL = "jdk.virtualThreadScheduler.mpscSteal";

	static final String PARALLELISM = "jdk.virtualThreadScheduler.parallelism";

	static final String MAX_POOL_SIZE = "jdk.virtualThreadScheduler.maxPoolSize";

	static final String IMPL_CLASS = "jdk.virtualThreadScheduler.implClass";

	/** The carrier count of the install in this JVM, or 0. */
	private static int installed;

	/**
	 * Required by {@link java.util.ServiceLoader}.
	 */
	public MpscActorSchedulerProvider() {
	}

	/** Whether the JDK runs the MPSC scheduler. Never throws. */
	@Override
	public boolean isAvailable() {
		try {
			return Boolean.getBoolean(USE_MPSC) && MpscPool.running();
		} catch (Throwable e) {
			return false;
		}
	}

	/**
	 * A system found by discovery: the flags chose the MPSC scheduler, or an
	 * earlier install did. It has as many carriers as the JDK.
	 */
	@Override
	public ActorScheduler create() {
		synchronized (MpscActorSchedulerProvider.class) {
			if (installed > 0) {
				return new MpscActorScheduler(installed);
			}
			// As the JDK counts its carriers.
			int count = Integer.getInteger(PARALLELISM, Runtime.getRuntime().availableProcessors());
			Integer max = Integer.getInteger(MAX_POOL_SIZE);
			return new MpscActorScheduler(max == null ? count : Math.min(count, max));
		}
	}

	@Override
	public ActorScheduler create(Carriers.Mpsc carriers) {
		return new MpscActorScheduler(carriers.count());
	}

	/**
	 * {@inheritDoc}
	 *
	 * <p>
	 * Sets the properties, then checks that the scheduler is the MPSC one. If it is
	 * not, it removes the properties it set and throws. Only the count matters: two
	 * pools of the same count are the same pool, whatever their {@code affine} and
	 * {@code pinned}.
	 */
	@Override
	public boolean install(Carriers.Mpsc carriers) {
		int count = carriers.count();
		synchronized (MpscActorSchedulerProvider.class) {
			if (installed > 0) {
				if (installed != count) {
					throw new IllegalStateException("this JVM's MPSC pool is already installed with " + installed
							+ " carriers, and cannot also be " + carriers);
				}
				return true;
			}
			if (System.getProperty(IMPL_CLASS) != null) {
				throw new IllegalStateException("-D" + IMPL_CLASS + " is set, so this JVM runs another scheduler:"
						+ " cannot install " + carriers);
			}
			if (System.getProperty(USE_MPSC) != null) {
				throw new IllegalStateException("-D" + USE_MPSC + " is on the command line, so the scheduler is"
						+ " configured there: cannot also configure it as " + carriers
						+ ". Drop the -D flags or the carriers(...) call");
			}
			List<String> added = set(carriers);
			try {
				if (!MpscPool.running()) {
					throw new IllegalStateException("this JVM does not run the MPSC scheduler: a JDK without it, or a"
							+ " virtual thread started before " + carriers + " could be installed");
				}
			} catch (IllegalStateException e) {
				added.forEach(System::clearProperty);
				throw e;
			} catch (Throwable e) {
				added.forEach(System::clearProperty);
				throw new IllegalStateException("could not install " + carriers + ": " + e, e);
			}
			installed = count;
			return true;
		}
	}

	/**
	 * Sets the properties {@code carriers} stands for, after checking that none is
	 * set to another value, and that no {@code maxPoolSize} caps the carriers.
	 * Returns those it added.
	 */
	private static List<String> set(Carriers.Mpsc carriers) {
		int count = carriers.count();
		String max = System.getProperty(MAX_POOL_SIZE);
		if (max != null && !(max.matches("[0-9]{1,9}") && Integer.parseInt(max) >= count)) {
			throw new IllegalStateException("-D" + MAX_POOL_SIZE + "=" + max + " is set: the JDK would not start the "
					+ count + " carriers of " + carriers);
		}
		Map<String, String> properties = new LinkedHashMap<>();
		properties.put(PARALLELISM, Integer.toString(count));
		properties.put(STEAL, "true");
		properties.put(USE_MPSC, "true");
		properties.forEach((key, value) -> {
			String current = System.getProperty(key);
			if (current != null && !current.equals(value)) {
				throw new IllegalStateException("-D" + key + "=" + current + " is already set, and conflicts with "
						+ carriers + ", which sets it to " + value);
			}
		});
		List<String> added = new ArrayList<>();
		properties.forEach((key, value) -> {
			if (System.getProperty(key) == null) {
				System.setProperty(key, value);
				added.add(key);
			}
		});
		return added;
	}
}
