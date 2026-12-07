import GuestSuite
import TarwinHV

// On-target §34.1 Hypervisor mechanism cases. These cases do not emulate a
// virtual machine and do not claim guest-boot acceptance: they execute the
// production admission, ownership, clock, dirty-log, mapping-lifetime and
// device-assignment state machines in the freestanding image. The generic
// hypervisor behavior rows then let the controller distinguish a complete
// mechanism observation from a boot log or a bare pass row.

private func hypervisorHost(
  nested: Bool = true, confidential: Bool = true, attestation: Bool = true,
  nestedConfidential: Bool = true
) -> GuestCapabilities {
  GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: nested, confidential: confidential, attestation: attestation,
    nestedConfidential: nestedConfidential, addressBits: 48, cpuFeatures: 0b1111)
}

private func hypervisorAccess(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "access"
  ) { checks in
    let host = hypervisorHost()
    checks.expect(
      admitGuest(host, 48, 0b1010, false, false, true, false, 0) == .ok,
      "a machine with entitlement and available host features is admitted")
    checks.expect(
      admitGuest(host, 48, 0, false, false, false, true, 63) == .ok,
      "resource authority admits the last machine slot")
    checks.expect(
      admitGuest(host, 48, 0, false, false, false, false, 0) == .accessDenied,
      "neither entitlement nor resource authority admits no machine")
    checks.expect(
      admitGuest(host, 48, 0, false, false, true, true, 64) == .limit,
      "the sixty-fifth live machine is a limit before feature admission")
    checks.expect(
      admitGuest(host, 0, 0, false, false, true, false, 0) == .invalid,
      "a zero-width address space is invalid")
    checks.expect(
      admitGuest(host, 64, 0, false, false, true, false, 0) == .invalid,
      "an address width above sixty-three bits is invalid")

    let noStageTwo = GuestCapabilities(
      stageTwo: false, interruptController: true, architecturalTimer: true,
      nested: true, confidential: true, attestation: true, nestedConfidential: true,
      addressBits: 48, cpuFeatures: 0b1111)
    checks.expect(
      admitGuest(noStageTwo, 48, 0, false, false, true, false, 0) == .featureUnavailable,
      "missing stage-two translation refuses the machine")
    checks.expect(
      admitGuest(host, 49, 0, false, false, true, false, 0) == .featureUnavailable,
      "address bits outside the host intersection refuse the machine")
    checks.expect(
      admitGuest(host, 48, 0b1_0000, false, false, true, false, 0) == .featureUnavailable,
      "a CPU feature outside the host intersection refuses the machine")
    checks.expect(
      admitGuest(host, 48, 0, true, false, true, false, 0) == .ok,
      "nested execution is admitted when the host exposes it")
    checks.expect(
      admitGuest(host, 48, 0, false, true, true, false, 0) == .ok,
      "confidential execution is admitted with attestation")
    checks.expect(
      admitGuest(
        hypervisorHost(nested: false), 48, 0, true, false, true, false, 0)
        == .featureUnavailable,
      "nested execution without the host feature is refused")
    checks.expect(
      admitGuest(
        hypervisorHost(attestation: false), 48, 0, false, true, true, false, 0)
        == .featureUnavailable,
      "confidential execution without attestation is refused")
    checks.expect(
      admitGuest(
        hypervisorHost(nestedConfidential: false), 48, 0, true, true, true, false, 0)
        == .featureUnavailable,
      "nested confidential execution requires its composed feature")
    checks.completeSegment(0)
  }
}

private func hypervisorCreatorThread(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "creator-thread"
  ) { checks in
    var cpu = VirtualCpuState(creator: 7)
    checks.expect(cpu.begin(8) == .deny, "a noncreator thread cannot enter the vCPU")
    checks.expect(cpu.begin(7) == .enter, "the creator enters an idle vCPU")
    checks.expect(cpu.begin(7) == .busy, "a running vCPU cannot be entered again")
    checks.expect(cpu.finish(.hypercall) == .hypercall, "the creator receives the real exit")
    checks.expect(cpu.begin(7) == .enter, "the finished vCPU can run again")

    // A wait-for-interrupt exit is not a polling loop: without a pending
    // interrupt the creator blocks in the kernel controller, and the
    // controller's arrival edge is exactly the wake owed to it.
    _ = cpu.finish(.wait)
    checks.expect(cpu.begin(7, interruptPending: false) == .block, "an idle waiting vCPU blocks")
    checks.expect(cpu.interruptArrived(), "an interrupt arrival wakes the blocked creator")
    checks.expect(cpu.begin(7, interruptPending: true) == .enter, "a deliverable interrupt enters the wait")
    _ = cpu.finish(.wait)
    checks.expect(cpu.begin(8, interruptPending: true) == .deny, "the idle wait is still creator-owned")
    checks.completeSegment(0)
  }
}

private func hypervisorCancelRunning(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "cancel-running"
  ) { checks in
    var cpu = VirtualCpuState(creator: 7)
    checks.expect(cpu.begin(7) == .enter, "the cancellation case starts one run")
    checks.expect(cpu.requestExit(), "cancellation of a running vCPU asks for the CPU kick")
    checks.expect(cpu.finish(.mmio) == .canceled, "the in-flight exit is reported as canceled")

    checks.expect(!cpu.requestExit(), "cancellation of a stopped vCPU needs no kick")
    checks.expect(cpu.begin(7) == .cancel, "the stopped cancellation is consumed before entry")
    checks.expect(cpu.begin(7) == .enter, "the consumed cancellation does not cancel a later run")
    checks.expect(cpu.finish(.hypercall) == .hypercall, "the later run reports its own exit")

    _ = cpu.finish(.wait)
    checks.expect(cpu.begin(7, interruptPending: false) == .block, "the cancellation case blocks one wait")
    checks.expect(cpu.requestExit(), "cancellation of a blocked run asks for a wake")
    checks.expect(cpu.interruptArrived(), "the cancellation wake is observed once")
    checks.expect(cpu.begin(7, interruptPending: false) == .cancel, "the blocked run is canceled before re-entry")
    checks.completeSegment(0)
  }
}

private func hypervisorTimerOffset(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "timer-offset"
  ) { checks in
    guard let clock = GuestClock(host: 1_000, guest: 5_000, numerator: 2, denominator: 3) else {
      checks.fail("a nonzero guest clock scale is valid")
      return
    }
    checks.expect(clock.ticks(at: 999) == nil, "time before the host anchor has no guest tick")
    checks.expect(clock.ticks(at: 1_000) == 5_000, "the anchor maps exactly")
    checks.expect(clock.ticks(at: 1_150) == 5_100, "the rational scale is exact")
    checks.expect(clock.hostDeadline(for: 4_999) == 1_000, "a deadline before the anchor clamps to it")
    checks.expect(clock.hostDeadline(for: 5_001) == 1_002, "a fractional host deadline rounds up")
    checks.expect(clock.hostDeadline(for: 5_002) == 1_003, "an exact host deadline does not round past itself")
    checks.expect(
      GuestClock(host: 0, guest: 0, numerator: 0, denominator: 1) == nil,
      "a zero numerator is invalid")
    checks.expect(
      GuestClock(host: 0, guest: 0, numerator: 1, denominator: 0) == nil,
      "a zero denominator is invalid")

    var comparator = GuestComparator(compare: 10, enabled: true, masked: false)
    var line = false
    var deliveryAttempts: UInt64 = 0
    checks.expect(
      comparator.update(at: 9) { value in
        deliveryAttempts &+= 1
        line = value
        return true
      }, "a below-compare update succeeds")
    checks.expect(deliveryAttempts == 0 && !line, "no edge is delivered before the compare")
    checks.expect(
      comparator.update(at: 10) { value in
        deliveryAttempts &+= 1
        line = value
        return true
      }, "the compare edge is delivered")
    checks.expect(deliveryAttempts == 1 && line, "reaching the compare asserts the level-triggered line")
    comparator.masked = true
    checks.expect(
      !comparator.update(at: 10) { _ in false },
      "a failed mask transition is reported")
    checks.expect(
      comparator.update(at: 10) { value in
        line = value
        return true
      }, "the failed transition is retried")
    checks.expect(!line, "masking retracts the level-triggered line")
    checks.completeSegment(0)
  }
}

private func hypervisorDirtyLog(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "dirty-log"
  ) { checks in
    let dirty = DirtyPages(first: 100, pages: 130)
    var words = InlineArray<4, UInt64>(repeating: 0)
    let load: (UInt64) -> UInt64 = { index in
      index < 4 ? words[Int(index)] : 0
    }
    let store: (UInt64, UInt64) -> Void = { index, value in
      if index < 4 { words[Int(index)] = value }
    }

    checks.expect(dirty.mark(100, 1, load, store), "the first page marks")
    checks.expect(words[0] == 1, "the first page marks bit zero")
    checks.expect(dirty.mark(162, 3, load, store), "a range crossing a word boundary marks")
    let expectedFirstWord = UInt64(1) | (UInt64(0b111) << 62)
    checks.expect(words[0] == expectedFirstWord && words[1] == 1, "the crossing range marks exact bits")
    checks.expect(!dirty.mark(99, 1, load, store), "a page before the logged extent is refused")
    checks.expect(!dirty.mark(229, 2, load, store), "a range after the logged extent is refused")
    checks.expect(!dirty.mark(100, 0, load, store), "an empty dirty range is refused")

    var sequence: UInt64 = 0
    var operations: UInt64 = 0
    func operation(_ code: UInt64) {
      sequence |= code << (operations * 8)
      operations &+= 1
    }
    let emitted = dirty.collectWord(
      0, load,
      { first, count in
        operation(1)
        return first == 100 && count == 64
      },
      store,
      { index, bits in
        operation(2)
        return index == 0 && bits == expectedFirstWord
      })
    checks.expect(emitted, "the first dirty word collects")
    checks.expect(
      operations == 2 && sequence == 0x0201,
      "collection re-arms and waits before emitting the word")
    checks.expect(words[0] == 0, "successful collection clears the emitted word")
    checks.expect(words[1] == 1, "successful collection does not clear the next word")

    words[1] = 3
    checks.expect(
      !dirty.collectWord(1, load, { _, _ in true }, store, { _, _ in false }),
      "failed emission fails the collection")
    checks.expect(words[1] == 3, "failed emission preserves the dirty bits")
    checks.expect(
      !dirty.collectWord(3, load, { _, _ in true }, store, { _, _ in true }),
      "a word outside the page range is refused")
    checks.completeSegment(0)
  }
}

private func hypervisorMapProtectUnmap(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "map-protect-unmap"
  ) { checks in
    checks.expect(validGuestRange(0, 4096, 1 << 44, 4096), "a page-aligned range is valid")
    checks.expect(validGuestRange(0, 16_384, 1 << 44, 16_384), "a sixteen-kibibyte range is valid")
    checks.expect(!validGuestRange(0, 8192, 1 << 44, 4096 + 1), "an unsupported page size is refused")
    checks.expect(!validGuestRange(1, 4096, 1 << 44, 4096), "an unaligned guest base is refused")
    checks.expect(!validGuestRange(0, 4097, 1 << 44, 4096), "a partial-page length is refused")
    checks.expect(!validGuestRange(0, 0, 1 << 44, 4096), "an empty guest range is refused")
    checks.expect(
      !validGuestRange(UInt64.max - 4095, 8192, UInt64.max, 4096),
      "a wrapped end address is refused")
    checks.expect(
      validMapping(0x4000, 0x2000, 0x4000, 1 << 40, 1 << 30, 4096, 3, 3),
      "a full-rights mapping within both extents is valid")
    checks.expect(
      validMapping(0x4000, 0x2000, 0x4000, 1 << 40, 1 << 30, 4096, 1, 3),
      "a narrower permission subset is valid")
    checks.expect(
      !validMapping(0x4000, 0x2000, 0x4000, 1 << 40, 1 << 30, 4096, 4, 3),
      "rights cannot widen through the mapping")
    checks.expect(
      !validMapping(0x4000, 0x2000, 0x4000, 1 << 40, 0x4000, 4096, 3, 3),
      "a memory-object overflow is refused")
    checks.expect(overlapsGuest(0x1000, 0x1000, 0x1fff, 0x1000), "touching interiors overlap")
    checks.expect(!overlapsGuest(0x1000, 0x1000, 0x2000, 0x1000), "adjacent extents do not overlap")

    var extent = GuestExtent()
    var sequence: UInt64 = 0
    var operations: UInt64 = 0
    var argumentsHold = true
    func operation(_ code: UInt64) {
      sequence |= code << (operations * 8)
      operations &+= 1
    }
    let pin: (UInt64, UInt64) -> UInt64 = { offset, length in
      operation(1)
      argumentsHold = argumentsHold && offset == 0x2000 && length == 0x4000
      return 41
    }
    let install: (UInt64, UInt64, UInt64, UInt64) -> Bool = { guest, length, token, rights in
      operation(2)
      argumentsHold = argumentsHold && guest == 0x8000 && length == 0x4000 && token == 41
      return rights == 3 || rights == 1
    }
    let unpin: (UInt64) -> Void = { token in
      operation(5)
      argumentsHold = argumentsHold && token == 41
    }
    checks.expect(
      extent.map(
        0x8000, 0x2000, 0x4000, 1 << 40, 1 << 30, 4096, 3, 3,
        pin, install, unpin),
      "the valid guest extent maps")
    checks.expect(
      operations == 2 && sequence == 0x0201 && extent.phase == .mapped && extent.pin == 41,
      "mapping pins backing before installing it")
    checks.expect(argumentsHold, "mapping passes the exact extent and backing token")

    operations = 0
    sequence = 0
    let detach: (UInt64, UInt64) -> Bool = { start, size in
      operation(3)
      return start == 0x8000 && size == 0x4000
    }
    let invalidate: (UInt64, UInt64) -> Bool = { start, size in
      operation(4)
      return start == 0x8000 && size == 0x4000
    }
    checks.expect(
      extent.trapWrites(true, detach: detach, invalidate: invalidate, install: install),
      "write trapping transitions the mapped extent")
    checks.expect(
      operations == 4 && sequence == 0x04020403 && extent.writeTrapped,
      "write trapping detaches, invalidates, reinstalls read-only and invalidates again")
    checks.expect(extent.pin == 41, "write trapping holds the backing pin")

    operations = 0
    sequence = 0
    checks.expect(
      extent.retire(detach, invalidate, unpin),
      "the write-trapped extent retires")
    checks.expect(
      operations == 3 && sequence == 0x050403 && extent.phase == .empty && extent.pin == 0,
      "retirement detaches, completes invalidation and only then unpins")
    checks.completeSegment(0)
  }
}

private func hypervisorDeviceAssignment(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "device-assignment"
  ) { checks in
    var assignment = Assignment()
    var sequence: UInt64 = 0
    var operations: UInt64 = 0
    var argumentsHold = true
    func operation(_ code: UInt64) {
      sequence |= code << (operations * 8)
      operations &+= 1
    }
    func record(_ code: UInt64, _ lease: UInt64) -> Bool {
      operation(code)
      argumentsHold = argumentsHold && lease == 77
      return true
    }
    let assigned = assignment.assign(
      9, 4, true, false, true, true, true,
      { vm, slot in
        operation(1)
        argumentsHold = argumentsHold && vm == 9 && slot == 4
        return 77
      },
      { record(2, $0) }, { record(3, $0) }, { record(4, $0) }, { record(5, $0) },
      { record(6, $0) }, { record(7, $0) }, { record(8, $0) }, { record(9, $0) })
    checks.expect(assigned == .ok, "a fully isolated assignment installs")
    checks.expect(assignment.state == .active, "the installed assignment is active")
    checks.expect(
      operations == 5 && sequence == 0x0504030201,
      "installation reserves, isolates DMA, routes interrupts, maps MMIO and enables in order")

    operations = 0
    sequence = 0
    checks.expect(
      assignment.release(
        { record(10, $0) }, { record(6, $0) }, { record(7, $0) }, { record(8, $0) },
        { record(9, $0) }),
      "the active assignment releases")
    checks.expect(
      operations == 5 && sequence == 0x090807060a,
      "release stops, removes MMIO, unroutes, detaches DMA and resets in reverse order")
    checks.expect(
      assignment.state == .free && assignment.lease == 0,
      "release leaves no assignment lease behind")

    var denied = Assignment()
    checks.expect(
      denied.assign(
        9, 4, false, false, true, true, true,
        { _, _ in 1 }, { _ in true }, { _ in true }, { _ in true }, { _ in true },
        { _ in true }, { _ in true }, { _ in true }, { _ in true })
        == .accessDenied,
      "assignment without scoped authority is denied")
    checks.expect(
      denied.assign(
        9, 4, true, false, false, true, true,
        { _, _ in 1 }, { _ in true }, { _ in true }, { _ in true }, { _ in true },
        { _ in true }, { _ in true }, { _ in true }, { _ in true })
        == .featureUnavailable,
      "assignment without complete DMA isolation is unavailable")
    checks.expect(denied.state == .free, "a denied assignment publishes no slot state")

    // A refused enable must roll back every earlier isolation step in reverse
    // order and return the lease. This is the fault-injection half of the
    // lifecycle, not a successful fast path.
    var rollback = Assignment()
    operations = 0
    sequence = 0
    let enableFails = rollback.assign(
      9, 4, true, false, true, true, true,
      { _, _ in 77 },
      { record(2, $0) }, { record(3, $0) }, { record(4, $0) },
      { lease in
        operation(5)
        argumentsHold = argumentsHold && lease == 77
        return false
      },
      { record(6, $0) }, { record(7, $0) }, { record(8, $0) }, { record(9, $0) })
    checks.expect(enableFails == .featureUnavailable, "a failed enable refuses the assignment")
    checks.expect(
      operations == 8 && sequence == 0x0908070605040302,
      "a failed install rolls back MMIO, interrupts, DMA and the reservation in reverse order")
    checks.expect(
      rollback.state == .free && rollback.lease == 0,
      "the rolled-back slot can be owned again")
    checks.expect(argumentsHold, "every assignment backend receives the reserved lease")
    checks.completeSegment(0)
  }
}

func hypervisorCases() -> [GuestCase] {
  [
    GuestCase("hv.access", hypervisorAccess),
    GuestCase("hv.creator-thread", hypervisorCreatorThread),
    GuestCase("hv.cancel-running", hypervisorCancelRunning),
    GuestCase("hv.timer-offset", hypervisorTimerOffset),
    GuestCase("hv.dirty-log", hypervisorDirtyLog),
    GuestCase("hv.map-protect-unmap", hypervisorMapProtectUnmap),
    GuestCase("hv.device-assignment", hypervisorDeviceAssignment),
  ] + hypervisorExitCases()
}
