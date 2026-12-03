import Foundation
import TarwinHV
import TarwinSyscall
import Testing

private func exit(_ reason: GuestExit) -> ExitRecord {
  ExitRecord(reason: reason, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
}

@Test func anIdleGuestIsNotReenteredUntilAnInterruptIsDeliverable() throws {
  var cpu = VirtualCpuState(creator: 7)
  var pending = false
  var entries = 0
  var blocks = 0
  func run(_ reason: GuestExit, onBlock: () -> Void = {}) -> Result<ExitRecord, HvError> {
    runIdleAwareCpu(
      TarwinCall.virtualCpuRun, thread: 7,
      arm: { cpu.begin($0, interruptPending: pending) },
      block: {
        blocks += 1
        onBlock()
      },
      enter: {
        entries += 1
        pending = false
        return exit(reason)
      }, finish: { cpu.finish($0) })
  }

  // A guest that has not waited is entered with nothing pending.
  #expect(try run(.wait).get().reason == .wait)
  #expect(entries == 1 && blocks == 0)

  // Re-entering the idle guest sleeps; the interrupt that arrives while
  // it sleeps is what lets it in, exactly once.
  var woken = false
  var entriesWhileAsleep = -1
  let resumed = run(.mmio) {
    entriesWhileAsleep = entries
    pending = true
    woken = cpu.interruptArrived()
  }
  #expect(try resumed.get().reason == .mmio)
  #expect(woken && entriesWhileAsleep == 1 && entries == 2 && blocks == 1)

  // No longer idle: the next run enters at once, and an interrupt arriving
  // for a vCPU that is not asleep wakes nobody.
  let nobody = cpu.interruptArrived()
  #expect(!nobody)
  #expect(try run(.wait).get().reason == .wait)
  #expect(entries == 3 && blocks == 1)

  // An interrupt already deliverable when the VMM re-enters: no sleep.
  pending = true
  #expect(try run(.shutdown).get().reason == .shutdown)
  #expect(entries == 4 && blocks == 1)
}

@Test func anExitRequestWakesASleepingRunAndLeavesTheGuestIdle() throws {
  var cpu = VirtualCpuState(creator: 7)
  var entries = 0
  var kicks = 0
  var wakes = 0
  func run(onBlock: () -> Void = {}) -> Result<ExitRecord, HvError> {
    runIdleAwareCpu(
      TarwinCall.virtualCpuRun, thread: 7, arm: { cpu.begin($0, interruptPending: false) },
      block: onBlock,
      enter: {
        entries += 1
        return exit(.wait)
      }, finish: { cpu.finish($0) })
  }
  func request() {
    let accepted = interruptIdleAwareRun(
      TarwinCall.virtualCpuRequestExit, request: { cpu.requestExitEffect() },
      kick: { kicks += 1 }, wake: { wakes += 1 })
    precondition(accepted)
  }
  #expect(try run().get().reason == .wait)
  let canceled = run(onBlock: request)
  #expect(try canceled.get().reason == .canceled)
  #expect(entries == 1 && wakes == 1 && kicks == 0)
  // Still idle: a second sleep needs a second wake, and a request made
  // while nobody sleeps is only latched.
  request()
  #expect(wakes == 1 && kicks == 0)
  #expect(try run().get().reason == .canceled)
  let again = run(onBlock: request)
  #expect(try again.get().reason == .canceled)
  #expect(entries == 1 && wakes == 2)

  // Another thread neither enters nor sleeps.
  let other = runIdleAwareCpu(
    TarwinCall.virtualCpuRun, thread: 8, arm: { cpu.begin($0, interruptPending: true) },
    block: { preconditionFailure("slept") }, enter: { exit(.wait) }, finish: { cpu.finish($0) })
  guard case .failure(.wrongThread) = other else {
    Issue.record("entered")
    return
  }
}

/// One vCPU's lock, pending bit and latched wake, as a platform supplies.
private final class IdleRig: @unchecked Sendable {
  let lock = NSLock()
  let wake = DispatchSemaphore(value: 0)
  var cpu = VirtualCpuState(creator: 1)
  var pending = false
  var entries = 0
  var delivered = 0

  func inject() {
    lock.lock()
    pending = true
    let wakeIt = cpu.interruptArrived()
    lock.unlock()
    if wakeIt { wake.signal() }
  }

  func run() -> GuestExit? {
    let result = runIdleAwareCpu(
      TarwinCall.virtualCpuRun, thread: 1,
      arm: { thread in
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.cpu.begin(thread, interruptPending: self.pending)
      },
      block: { self.wake.wait() },
      enter: {
        self.lock.lock()
        self.entries += 1
        if self.pending {
          self.pending = false
          self.delivered += 1
        }
        self.lock.unlock()
        return exit(.wait)
      },
      finish: { reason in
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.cpu.finish(reason)
      })
    if case .success(let record) = result { return record.reason }
    return nil
  }
}

@Test func noWakeIsLostBetweenAnIdleVcpuAndItsInterruptSource() async {
  // A guest that waits after every interrupt, and a source that posts the
  // next one as soon as the last was taken, racing the sleep each time.
  // Every interrupt is delivered by exactly one entry, and the vCPU never
  // enters without one: a lost wake would hang, a spin would over-enter.
  let rig = IdleRig()
  let rounds = 200_000
  #expect(rig.run() == .wait)
  let source = Thread {
    var sent = 0
    while sent < rounds {
      rig.lock.lock()
      let taken = !rig.pending
      rig.lock.unlock()
      if taken {
        rig.inject()
        sent += 1
      }
    }
  }
  source.start()
  let clock = ContinuousClock()
  let elapsed = clock.measure {
    while true {
      rig.lock.lock()
      let done = rig.delivered == rounds
      rig.lock.unlock()
      if done { break }
      #expect(rig.run() == .wait)
    }
  }
  #expect(rig.delivered == rounds && rig.entries == rounds + 1)
  // A wait and wake pair is a few lock operations and at most one thread
  // hand-off; far inside this bound even on a loaded machine.
  #expect(elapsed < .seconds(60))
}
