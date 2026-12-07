import XCTest

@testable import TarwinSync

private func withMutex(_ body: (UnsafeMutablePointer<KernelMutex>) -> Void) {
  let waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: 4)
  let state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
  waiters.initialize(repeating: MutexWaiter())
  state.initialize(to: MutexQueueState())
  defer {
    waiters.deinitialize()
    waiters.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
  }
  guard var mutex = KernelMutex(waiters: waiters, state: state) else {
    return XCTFail("mutex setup")
  }
  withUnsafeMutablePointer(to: &mutex) { mutexPointer in
    body(mutexPointer)
  }
}

final class ParavirtualMutexTests: XCTestCase {
  /// The architectural adaptive phase is caller-shaped exactly like the
  /// spinlock pause surfaces: an immediate acquisition does not pay even one
  /// relaxation hint, while a contended running owner receives the complete
  /// bounded hint sequence before sleeping admission.
  func testArchitecturalAdaptiveSpinInvokesPauseOnlyWhileContended() {
    withMutex { mutex in
      var immediatePauses = 0
      XCTAssertEqual(
        mutex.pointee.lock(
          thread: 1, context: 101, precedence: 5, ownerRunning: true,
          pause: { immediatePauses += 1 }),
        .acquired)
      XCTAssertEqual(immediatePauses, 0)

      let budget = KernelMutex.adaptiveSpinLimit(ownerRunning: true)
      var pauses = 0
      let result = mutex.pointee.lock(
        thread: 2, context: 202, precedence: 9, ownerRunning: true,
        pause: { pauses += 1 })
      guard case .queued(let ticket, _) = result else {
        return XCTFail("contended waiter did not queue: \(result)")
      }
      XCTAssertEqual(pauses, budget)
      XCTAssertTrue(mutex.pointee.cancel(ticket))

      pauses = 0
      let stopped = mutex.pointee.lock(
        thread: 2, context: 202, precedence: 9, ownerRunning: false,
        pause: { pauses += 1 })
      guard case .queued(let stoppedTicket, _) = stopped else {
        return XCTFail("waiter with a stopped owner did not queue: \(stopped)")
      }
      XCTAssertEqual(pauses, 0)
      XCTAssertTrue(mutex.pointee.cancel(stoppedTicket))
      XCTAssertEqual(mutex.pointee.unlock(thread: 1), .unlocked)
    }
  }

  /// A pause is outside every mutex gate, so release may happen inside the
  /// architecture hint. The next owner-word sample observes that release and
  /// acquisition completes through the ordinary fast path instead of
  /// consuming the rest of the spin budget or queueing.
  func testOwnerReleasedInsidePauseIsObservedBeforeQueueing() {
    withMutex { mutex in
      XCTAssertEqual(
        mutex.pointee.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false),
        .acquired)

      var pauses = 0
      let result = mutex.pointee.lock(
        thread: 2, context: 202, precedence: 9, ownerRunning: true,
        pause: {
          pauses += 1
          if pauses == 3 {
            XCTAssertEqual(mutex.pointee.unlock(thread: 1), .unlocked)
          }
        })
      XCTAssertEqual(result, .acquired)
      XCTAssertEqual(pauses, 3)
      XCTAssertEqual(mutex.pointee.unlock(thread: 2), .unlocked)
    }
  }

  /// Architectural relaxation remains outside interrupt masking exactly as
  /// the rest of adaptive spinning does; only the queue-gate admission edge
  /// is masked.
  func testInterruptAdaptiveSpinPausesBeforeMaskingTheStateGate() {
    withMutex { mutex in
      XCTAssertEqual(
        mutex.pointee.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false),
        .acquired)

      var events: [String] = []
      let result = mutex.pointee.lockInterrupts(
        thread: 2, context: 202, precedence: 9, ownerRunning: true,
        pause: {
          if events.isEmpty { events.append("pause") }
        },
        mask: {
          events.append("mask")
          return 0x5A
        },
        restore: { token in
          events.append(token == 0x5A ? "restore" : "wrong-token")
        })
      guard case .queued(let ticket, _) = result else {
        return XCTFail("interrupt-form waiter did not queue: \(result)")
      }
      XCTAssertEqual(events, ["pause", "mask", "restore"])
      XCTAssertTrue(mutex.pointee.cancel(ticket))
    }
  }

  /// Negative or missing paravirtual evidence is still architectural
  /// spinning, so it carries the caller's pause. Positive preemption evidence
  /// is different: spinning cannot make progress, and neither the no-yield
  /// form nor the bounded one-yield form may burn the pause budget before
  /// sleeping admission.
  func testParavirtualEvidenceControlsPauseShaping() {
    withMutex { mutex in
      XCTAssertEqual(
        mutex.pointee.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false),
        .acquired)

      let budget = KernelMutex.adaptiveSpinLimit(ownerRunning: true)
      var runningPauses = 0
      let running = mutex.pointee.lockParavirtual(
        thread: 2, context: 202, precedence: 6, ownerRunning: true,
        pause: { runningPauses += 1 },
        paravirtualOwner: { _ in
          MutexParavirtualOwnerEvidence(cpu: 7, preempted: false)
        })
      guard case .queued(let runningTicket, _) = running else {
        return XCTFail("waiter behind a running owner did not queue: \(running)")
      }
      XCTAssertEqual(runningPauses, budget)
      XCTAssertTrue(mutex.pointee.cancel(runningTicket))

      var preemptedPauses = 0
      let preempted = mutex.pointee.lockParavirtual(
        thread: 2, context: 202, precedence: 6, ownerRunning: true,
        pause: { preemptedPauses += 1 },
        paravirtualOwner: { _ in
          MutexParavirtualOwnerEvidence(cpu: 7, preempted: true)
        })
      guard case .queued(let preemptedTicket, _) = preempted else {
        return XCTFail("waiter behind a preempted owner did not queue: \(preempted)")
      }
      XCTAssertEqual(preemptedPauses, 0)
      XCTAssertTrue(mutex.pointee.cancel(preemptedTicket))

      var yieldPauses = 0
      var yields = 0
      let yielded = mutex.pointee.lockParavirtualYield(
        thread: 2, context: 202, precedence: 6, ownerRunning: true,
        pause: { yieldPauses += 1 },
        paravirtualOwner: { _ in
          MutexParavirtualOwnerEvidence(cpu: 7, preempted: true)
        },
        yieldToOwner: { _ in yields += 1 })
      guard case .queued(let yieldedTicket, _) = yielded else {
        return XCTFail("yielding waiter did not queue: \(yielded)")
      }
      XCTAssertEqual(yields, 1)
      XCTAssertEqual(yieldPauses, 0)
      XCTAssertTrue(mutex.pointee.cancel(yieldedTicket))
    }
  }

  /// A waiter behind a host-preempted owner cannot make progress by
  /// spinning. With directed-yield evidence it yields once to the owner's
  /// virtual CPU and then uses the sleeping-queue path when the owner is
  /// still preempted, rather than issuing an unbounded hypercall stream.
  func testPreemptedOwnerYieldsOnceThenQueues() {
    withMutex { mutex in
      XCTAssertEqual(
        mutex.pointee.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false),
        .acquired)

      var probedOwners: [UInt64] = []
      var yields: [UInt64] = []
      let result = mutex.pointee.lockParavirtualYield(
        thread: 2, context: 202, precedence: 9, ownerRunning: true,
        paravirtualOwner: { owner in
          probedOwners.append(owner)
          return MutexParavirtualOwnerEvidence(cpu: 7, preempted: true)
        },
        yieldToOwner: { cpu in yields.append(cpu) })

      guard case .queued(_, let donation) = result else {
        return XCTFail("waiter behind a still-preempted owner did not queue: \(result)")
      }
      XCTAssertEqual(donation, MutexDonation(owner: 1, context: 202, precedence: 9))
      XCTAssertEqual(yields, [7])
      XCTAssertEqual(probedOwners.first, 1)
    }
  }

  /// Steal-time evidence is useful even when the hypervisor has no directed
  /// yield call: preemption still stops adaptive spinning immediately
  /// instead of consuming the architectural spin budget.
  func testPreemptedOwnerWithoutYieldStopsSpinning() {
    withMutex { mutex in
      XCTAssertEqual(
        mutex.pointee.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false),
        .acquired)

      var samples = 0
      let result = mutex.pointee.lockParavirtual(
        thread: 2, context: 202, precedence: 6, ownerRunning: true,
        paravirtualOwner: { _ in
          samples += 1
          return MutexParavirtualOwnerEvidence(cpu: 7, preempted: true)
        })

      guard case .queued = result else {
        return XCTFail("waiter without a yield call did not queue: \(result)")
      }
      XCTAssertEqual(samples, 1)
    }
  }

  /// Absent or not-preempted evidence is the architectural fallback: the
  /// acquisition keeps the ordinary bounded spin and never manufactures a
  /// yield hint.
  func testMissingOrNegativeEvidenceUsesArchitecturalSpinFallback() {
    withMutex { mutex in
      XCTAssertEqual(
        mutex.pointee.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false),
        .acquired)

      let budget = KernelMutex.adaptiveSpinLimit(ownerRunning: true)
      var missingSamples = 0
      var missingYields = 0
      let missing = mutex.pointee.lockParavirtualYield(
        thread: 2, context: 202, precedence: 6, ownerRunning: true,
        paravirtualOwner: { _ in
          missingSamples += 1
          return nil
        },
        yieldToOwner: { _ in missingYields += 1 })
      guard case .queued = missing else {
        return XCTFail("waiter with no paravirtual evidence did not queue: \(missing)")
      }
      XCTAssertEqual(missingSamples, budget)
      XCTAssertEqual(missingYields, 0)

      var runningSamples = 0
      let running = mutex.pointee.lockParavirtualYield(
        thread: 3, context: 303, precedence: 6, ownerRunning: true,
        paravirtualOwner: { _ in
          runningSamples += 1
          return MutexParavirtualOwnerEvidence(cpu: 7, preempted: false)
        },
        yieldToOwner: { _ in missingYields += 1 })
      guard case .queued = running else {
        return XCTFail("waiter behind a running owner did not queue: \(running)")
      }
      XCTAssertEqual(runningSamples, budget)
      XCTAssertEqual(missingYields, 0)
    }
  }

  /// Yield is outside the lock's gates, so an owner released while the
  /// hypercall is in progress is observed by the post-yield owner-word
  /// recheck and acquisition succeeds through the ordinary fast path.
  func testOwnerReleasedDuringYieldIsAcquiredAfterRecheck() {
    withMutex { mutex in
      XCTAssertEqual(
        mutex.pointee.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false),
        .acquired)

      var yields = 0
      let result = mutex.pointee.lockParavirtualYield(
        thread: 2, context: 202, precedence: 6, ownerRunning: true,
        paravirtualOwner: { _ in
          MutexParavirtualOwnerEvidence(cpu: 7, preempted: true)
        },
        yieldToOwner: { cpu in
          XCTAssertEqual(cpu, 7)
          yields += 1
          XCTAssertEqual(mutex.pointee.unlock(thread: 1), .unlocked)
        })

      XCTAssertEqual(result, .acquired)
      XCTAssertEqual(yields, 1)
      XCTAssertEqual(mutex.pointee.unlock(thread: 2), .unlocked)
    }
  }

  /// A directed yield is not interrupt-critical-section work. It stays
  /// before the architecture mask, while admission and inheritance mutation
  /// retain the exact masked ordering of the ordinary interrupt-safe form.
  func testInterruptFormYieldsBeforeMaskingTheStateGate() {
    withMutex { mutex in
      XCTAssertEqual(
        mutex.pointee.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false),
        .acquired)

      var events: [String] = []
      let result = mutex.pointee.lockParavirtualYieldInterrupts(
        thread: 2, context: 202, precedence: 9, ownerRunning: true,
        mask: {
          events.append("mask")
          return 0xA5
        },
        restore: { token in
          events.append(token == 0xA5 ? "restore" : "wrong-token")
        },
        paravirtualOwner: { _ in
          MutexParavirtualOwnerEvidence(cpu: 7, preempted: true)
        },
        yieldToOwner: { _ in events.append("yield") })

      guard case .queued(_, let donation) = result else {
        return XCTFail("interrupt-form waiter did not queue: \(result)")
      }
      XCTAssertEqual(donation, MutexDonation(owner: 1, context: 202, precedence: 9))
      XCTAssertEqual(events, ["yield", "mask", "restore"])
    }
  }

  /// Preempted-owner admission remains bounded queue work at a full waiter
  /// population: one probe/yield decision, heap insertion or cancellation
  /// unlink, and never a scan or repeated hypercall stream proportional to
  /// the number of sleepers. The rotation restores the same full queue, so
  /// XCTest repetitions measure one steady state.
  func testPreemptedOwnerAdmissionBenchmarkAtScale() {
    let capacity = 1024
    let waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: capacity)
    let state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: MutexWaiter())
    state.initialize(to: MutexQueueState())
    defer {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
    }
    guard var mutex = KernelMutex(waiters: waiters, state: state) else {
      return XCTFail("mutex setup")
    }

    XCTAssertEqual(
      mutex.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false), .acquired)
    for thread in 2...UInt64(capacity) {
      guard case .queued = mutex.lock(
        thread: thread, context: thread * 100, precedence: 6, ownerRunning: false)
      else { return XCTFail("initial thread \(thread) did not queue") }
    }

    var failed = false
    var yields = 0
    withUnsafeMutablePointer(to: &mutex) { mutexPointer in
      measure {
        for round in 0..<256 {
          let result = mutexPointer.pointee.lockParavirtualYield(
            thread: UInt64(capacity + 1), context: UInt64(20_000 + round), precedence: 9,
            ownerRunning: true,
            paravirtualOwner: { _ in
              MutexParavirtualOwnerEvidence(cpu: 7, preempted: true)
            },
            yieldToOwner: { _ in yields &+= 1 })
          guard case .queued(let ticket, _) = result else {
            failed = true
            continue
          }
          guard mutexPointer.pointee.cancel(ticket) else {
            failed = true
            continue
          }
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(yields, 0)
  }
}
