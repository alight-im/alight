import TarwinHV
import Testing

// §34.1 hypervisor suite: admission, vCPU ownership/cancellation, guest
// clocks, dirty logging and mapping lifetime. These are mechanism conformance
// pins over the package boundary; they are not guest-boot or physical evidence.

private func hostCapabilities(
  nested: Bool = true, confidential: Bool = true, attestation: Bool = true,
  nestedConfidential: Bool = true
) -> GuestCapabilities {
  GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: nested, confidential: confidential, attestation: attestation,
    nestedConfidential: nestedConfidential, addressBits: 48, cpuFeatures: 0b1111)
}

@Test func hypervisorGuestAdmissionIsExactAndFailsClosed() {
  let host = hostCapabilities()
  #expect(admitGuest(host, 48, 0b1010, false, false, true, false, 0) == .ok)
  #expect(admitGuest(host, 48, 0, false, false, false, true, 63) == .ok)

  // Authority comes first, then the section 32 machine population, then the
  // request shape. Neither authority bit alone may be bypassed by policy.
  #expect(admitGuest(host, 48, 0, false, false, false, false, 0) == .accessDenied)
  #expect(admitGuest(host, 48, 0, false, false, true, true, 64) == .limit)
  #expect(admitGuest(host, 0, 0, false, false, true, false, 0) == .invalid)
  #expect(admitGuest(host, 64, 0, false, false, true, false, 0) == .invalid)

  // Mandatory stage-two, interrupt and timer support cannot be negotiated away.
  var missing = hostCapabilities()
  missing = GuestCapabilities(
    stageTwo: false, interruptController: true, architecturalTimer: true,
    nested: true, confidential: true, attestation: true, nestedConfidential: true,
    addressBits: 48, cpuFeatures: 0b1111)
  #expect(admitGuest(missing, 48, 0, false, false, true, false, 0) == .featureUnavailable)
  #expect(admitGuest(host, 49, 0, false, false, true, false, 0) == .featureUnavailable)
  #expect(admitGuest(host, 48, 0b1_0000, false, false, true, false, 0) == .featureUnavailable)

  // Optional modes have independent refusal rules. Confidential execution is
  // not evidence without attestation, and nested confidential execution needs
  // the composed feature, not merely the two independent features.
  #expect(admitGuest(host, 48, 0, true, false, true, false, 0) == .ok)
  #expect(admitGuest(host, 48, 0, false, true, true, false, 0) == .ok)
  #expect(
    admitGuest(
      hostCapabilities(nested: false), 48, 0, true, false, true, false, 0)
      == .featureUnavailable)
  #expect(
    admitGuest(
      hostCapabilities(attestation: false), 48, 0, false, true, true, false, 0)
      == .featureUnavailable)
  #expect(
    admitGuest(
      hostCapabilities(nestedConfidential: false), 48, 0, true, true, true, false, 0)
      == .featureUnavailable)
}

@Test func hypervisorRangesRejectWraparoundPartialPagesAndRightsWidening() {
  #expect(validGuestRange(0, 4096, 1 << 44, 4096))
  #expect(validGuestRange(0, 16_384, 1 << 44, 16_384))
  #expect(!validGuestRange(0, 8192, 1 << 44, 4096 + 1))
  #expect(!validGuestRange(1, 4096, 1 << 44, 4096))
  #expect(!validGuestRange(0, 4097, 1 << 44, 4096))
  #expect(!validGuestRange(0, 0, 1 << 44, 4096))
  #expect(!validGuestRange(UInt64.max - 4095, 8192, UInt64.max, 4096))

  // The memory-object range and guest range are checked independently with
  // subtraction; permission bits are an exact subset of the original rights.
  #expect(validMapping(0x4000, 0x2000, 0x4000, 1 << 40, 1 << 30, 4096, 3, 3))
  #expect(validMapping(0x4000, 0x2000, 0x4000, 1 << 40, 1 << 30, 4096, 1, 3))
  #expect(!validMapping(0x4000, 0x2000, 0x4000, 1 << 40, 1 << 30, 4096, 4, 3))
  #expect(!validMapping(0x4000, 0x2000, 0x4000, 1 << 40, 1 << 30, 4096, 0, 3))
  #expect(!validMapping(0x4000, 0x2000, 0x4000, 1 << 40, 0x4000, 4096, 3, 3))

  #expect(overlapsGuest(0x1000, 0x1000, 0x1fff, 0x1000))
  #expect(!overlapsGuest(0x1000, 0x1000, 0x2000, 0x1000))
  #expect(!overlapsGuest(0x1000, 0, 0x1000, 1))
}

@Test func hypervisorVcpuRunsOnlyOnCreatorAndCancellationWins() {
  var cpu = VirtualCpuState(creator: 7)
  let deniedBegin = cpu.begin(8)
  let firstBegin = cpu.begin(7)
  let busyBegin = cpu.begin(7)
  let exitWhileRunning = cpu.requestExit()
  let canceledFinish = cpu.finish(.mmio)
  #expect(deniedBegin == .deny)
  #expect(firstBegin == .enter)
  #expect(busyBegin == .busy)
  #expect(exitWhileRunning)
  #expect(canceledFinish == .canceled)

  // A cancellation posted while the vCPU is not running is consumed before
  // the next entry: it must not become a spurious cancel of a later run.
  let exitWhileStopped = cpu.requestExit()
  let canceledBegin = cpu.begin(7)
  let secondBegin = cpu.begin(7)
  let finishedHypercall = cpu.finish(.hypercall)
  #expect(!exitWhileStopped)
  #expect(canceledBegin == .cancel)
  #expect(secondBegin == .enter)
  #expect(finishedHypercall == .hypercall)

  // Section 32: indexes and machine populations stop at 512. A full machine
  // or an index past it is a limit and a duplicate index is busy, never a
  // partially created vCPU. The host's processor count is no bound.
  #expect(admitVcpu(511, false, 511) == .ok)
  #expect(admitVcpu(512, false, 511) == .limit)
  #expect(admitVcpu(0, false, 512) == .limit)
  #expect(admitVcpu(0, true, 0) == .busy)
}

@Test func hypervisorGuestClockScalesAndRoundsExactly() {
  let clock = GuestClock(host: 1_000, guest: 5_000, numerator: 2, denominator: 3)
  #expect(clock != nil)
  guard let clock else { return }
  #expect(clock.ticks(at: 999) == nil)
  #expect(clock.ticks(at: 1_000) == 5_000)
  #expect(clock.ticks(at: 1_150) == 5_100)
  // Comparator deadlines round up so the host never wakes before the guest's
  // requested tick; exact ratios do not gain an extra tick.
  #expect(clock.hostDeadline(for: 4_999) == 1_000)
  #expect(clock.hostDeadline(for: 5_001) == 1_002)
  #expect(clock.hostDeadline(for: 5_002) == 1_003)
  #expect(GuestClock(host: 0, guest: 0, numerator: 0, denominator: 1) == nil)
  #expect(GuestClock(host: 0, guest: 0, numerator: 1, denominator: 0) == nil)
}

@Test func hypervisorComparatorIsLevelTriggeredAndRetriable() {
  var comparator = GuestComparator(compare: 10, enabled: true, masked: false)
  var line = false
  var attempts: [Bool] = []
  let belowCompare = comparator.update(at: 9) { value in attempts.append(value); line = value; return true }
  #expect(belowCompare)
  #expect(attempts.isEmpty)
  let reachedCompare = comparator.update(at: 10) { value in attempts.append(value); line = value; return true }
  #expect(reachedCompare)
  #expect(attempts == [true])
  #expect(line)
  // A failed edge delivery leaves the recorded level unchanged so the next
  // update retries the transition rather than losing the interrupt.
  comparator.masked = true
  let failedMaskTransition = comparator.update(at: 10) { _ in false }
  let retriedMaskTransition = comparator.update(at: 10) { value in line = value; return true }
  #expect(!failedMaskTransition)
  #expect(retriedMaskTransition)
  #expect(!line)
}

@Test func hypervisorDirtyBitmapMarksExactWordsAndCollectsAfterRearm() {
  let dirty = DirtyPages(first: 100, pages: 130)
  var words: [UInt64: UInt64] = [:]
  let load: (UInt64) -> UInt64 = { words[$0] ?? 0 }
  let store: (UInt64, UInt64) -> Void = { words[$0] = $1 }

  #expect(dirty.mark(100, 1, load, store))
  #expect(words[0] == 1)
  #expect(dirty.mark(162, 3, load, store))
  let expectedFirstWord = UInt64(1) | (UInt64(0b111) << 62)
  #expect(words[0] == expectedFirstWord)
  #expect(words[1] == 1)
  #expect(!dirty.mark(99, 1, load, store))
  #expect(!dirty.mark(229, 2, load, store))
  #expect(!dirty.mark(100, 0, load, store))

  var events: [String] = []
  let emitted = dirty.collectWord(
    0, load,
    { first, count in
      events.append("rearm:\(first):\(count)")
      return true
    },
    store,
    { index, bits in
      events.append("emit:\(index):\(bits)")
      return bits == words[index]
    })
  #expect(emitted)
  #expect(events == ["rearm:100:64", "emit:0:\(expectedFirstWord)"])
  #expect(words[0] == 0)
  #expect(words[1] == 1)

  // Failed emission preserves the bits for a later migration pass; a word
  // outside the page range performs no rearm, emit or clear.
  words[1] = 3
  #expect(!dirty.collectWord(1, load, { _, _ in true }, store, { _, _ in false }))
  #expect(words[1] == 3)
  #expect(!dirty.collectWord(3, load, { _, _ in true }, store, { _, _ in true }))
}

@Test func hypervisorGuestExtentLifecyclePinsAcrossInvalidation() {
  var extent = GuestExtent()
  var events: [String] = []
  let nextPin: UInt64 = 41
  let pin: (UInt64, UInt64) -> UInt64 = { offset, length in
    events.append("pin:\(offset):\(length)")
    return nextPin
  }
  let install: (UInt64, UInt64, UInt64, UInt64) -> Bool = { guest, length, token, rights in
    events.append("install:\(guest):\(length):\(token):\(rights)")
    return true
  }
  let unpin: (UInt64) -> Void = { events.append("unpin:\($0)") }
  let mapped = extent.map(0x8000, 0x2000, 0x4000, 1 << 40, 1 << 30, 4096, 3, 3, pin, install, unpin)
  #expect(mapped)
  #expect(events == ["pin:8192:16384", "install:32768:16384:41:3"])
  #expect(extent.phase == .mapped)
  #expect(extent.pin == 41)

  // Write trapping is a stop/detach/invalidate/reinstall/invalidate sequence;
  // the backing pin is held across both translations.
  events.removeAll()
  let trapped = extent.trapWrites(
    true,
    detach: { start, size in events.append("detach:\(start):\(size)"); return true },
    invalidate: { start, size in events.append("invalidate:\(start):\(size)"); return true },
    install: install)
  #expect(trapped)
  #expect(
    events == [
      "detach:32768:16384", "invalidate:32768:16384", "install:32768:16384:41:1",
      "invalidate:32768:16384",
    ])
  #expect(extent.writeTrapped)

  // Retirement invalidates before unpinning. A successful lifecycle leaves no
  // backing token or permission behind for a future extent to inherit.
  events.removeAll()
  let retired = extent.retire(
    { start, size in events.append("detach:\(start):\(size)"); return true },
    { start, size in events.append("shootdown:\(start):\(size)"); return true },
    unpin)
  #expect(retired)
  #expect(events == ["detach:32768:16384", "shootdown:32768:16384", "unpin:41"])
  #expect(extent.phase == .empty)
  #expect(extent.pin == 0)
}

@Test func hypervisorAssignmentReleasesIsolatedResourcesInReverseOrder() {
  var assignment = Assignment()
  var events: [String] = []
  let assigned = assignment.assign(
    9, 4, true, false, true, true, true,
    { vm, slot in events.append("reserve:\(vm):\(slot)"); return 77 },
    { lease in events.append("dma:\(lease)"); return true },
    { lease in events.append("interrupts:\(lease)"); return true },
    { lease in events.append("mmio:\(lease)"); return true },
    { lease in events.append("enable:\(lease)"); return true },
    { lease in events.append("remove-mmio:\(lease)"); return true },
    { lease in events.append("unroute:\(lease)"); return true },
    { lease in events.append("detach-dma:\(lease)"); return true },
    { lease in events.append("reset:\(lease)"); return true })
  #expect(assigned == .ok)
  #expect(assignment.state == .active)
  #expect(events == ["reserve:9:4", "dma:77", "interrupts:77", "mmio:77", "enable:77"])

  events.removeAll()
  let released = assignment.release(
    { lease in events.append("stop:\(lease)"); return true },
    { lease in events.append("remove-mmio:\(lease)"); return true },
    { lease in events.append("unroute:\(lease)"); return true },
    { lease in events.append("detach-dma:\(lease)"); return true },
    { lease in events.append("reset:\(lease)"); return true })
  #expect(released)
  #expect(events == ["stop:77", "remove-mmio:77", "unroute:77", "detach-dma:77", "reset:77"])
  #expect(assignment.state == .free)
  #expect(assignment.lease == 0)

  // Device assignment requires both scoped authority and complete DMA,
  // interrupt-remapping and MMIO isolation. No partial device access is a
  // fallback mode.
  var denied = Assignment()
  let deniedWithoutAuthority = denied.assign(
    9, 4, false, false, true, true, true,
    { _, _ in 1 }, { _ in true }, { _ in true }, { _ in true }, { _ in true },
    { _ in true }, { _ in true }, { _ in true }, { _ in true })
  let deniedWithoutIsolation = denied.assign(
    9, 4, true, false, false, true, true,
    { _, _ in 1 }, { _ in true }, { _ in true }, { _ in true }, { _ in true },
    { _ in true }, { _ in true }, { _ in true }, { _ in true })
  #expect(deniedWithoutAuthority == .accessDenied)
  #expect(deniedWithoutIsolation == .featureUnavailable)
  #expect(denied.state == .free)
}
