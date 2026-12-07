import TarwinMM
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinHV

func pin(_ offset: UInt64, _ length: UInt64) -> UInt64 { return 7 }
func installPage(_ g: UInt64, _ n: UInt64, _ token: UInt64, _ rights: UInt64) -> Bool {
  return token == 7
}
func noRelease(_ token: UInt64) {}
func yesRange(_ start: UInt64, _ n: UInt64) -> Bool { return true }
func noRange(_ start: UInt64, _ n: UInt64) -> Bool { return false }
func reserve(_ vm: UInt64, _ slot: UInt64) -> UInt64 { return 9 }
func okStep(_ token: UInt64) -> Bool { return token == 9 }
func failStep(_ token: UInt64) -> Bool { return false }

@Test
func quarantineUntilEveryTranslationIsInvalidated() {
  var space = GuestExtent()
  let firstMap = space.map(0, 0, 4096, 4096, 4096, 4096, 3, 3, pin, installPage, noRelease)
  #expect(firstMap)
  let prematureRetire = space.retire(yesRange, noRange, noRelease)
  #expect(!prematureRetire)
  #expect(space.pin == 7)
  let repeatMap = space.map(0, 0, 4096, 4096, 4096, 4096, 3, 3, pin, installPage, noRelease)
  #expect(!repeatMap)
  let retired = space.retire(noRange, yesRange, noRelease)
  #expect(retired)
  #expect(space.pin == 0)
  var slot = Assignment()
  let refused = slot.assign(
    1, 2, false, true, true, true, true, reserve, okStep, okStep, failStep, okStep,
    okStep, failStep, okStep, okStep)
  #expect(refused == HvError.featureUnavailable)
  #expect(slot.state == SlotState.interrupts)
  let partialRelease = slot.release(okStep, failStep, okStep, failStep, okStep)
  #expect(!partialRelease)
  #expect(slot.state == SlotState.draining)
  #expect(slot.translations)
  #expect(!slot.interrupts)
  let released = slot.release(failStep, failStep, failStep, okStep, okStep)
  #expect(released)
  #expect(slot.state == SlotState.free)
}

@Test
func refusedAssignmentRollsBackBeforeReturning() {
  var slot = Assignment()
  var events: [String] = []
  let answer = slot.assign(
    1, 2, false, true, true, true, true,
    { vm, number in events.append("reserve:\(vm):\(number)"); return 9 },
    { lease in events.append("dma:\(lease)"); return true },
    { lease in events.append("interrupts:\(lease)"); return true },
    { lease in events.append("mmio:\(lease)"); return true },
    { lease in events.append("enable:\(lease)"); return false },
    { lease in events.append("remove-mmio:\(lease)"); return true },
    { lease in events.append("unroute:\(lease)"); return true },
    { lease in events.append("detach-dma:\(lease)"); return true },
    { lease in events.append("reset:\(lease)"); return true })
  #expect(answer == .featureUnavailable)
  #expect(
    events == [
      "reserve:1:2", "dma:9", "interrupts:9", "mmio:9", "enable:9",
      "remove-mmio:9", "unroute:9", "detach-dma:9", "reset:9",
    ])
  #expect(slot.state == .free)
  #expect(slot.lease == 0)
  #expect(!slot.translations && !slot.interrupts && !slot.apertures)
}

nonisolated(unsafe) private var words: [UInt64] = [0, 0]
func word(_ i: UInt64) -> UInt64 { return words[Int(i)] }
func setWord(_ i: UInt64, _ n: UInt64) { words[Int(i)] = n }
func wantThree(_ i: UInt64, _ bits: UInt64) -> Bool { return i == 1 && bits == 3 }
@Test
func dirtyLogClipsTailAndRetainsOnFailedDelivery() {
  let log = DirtyPages(first: 4, pages: 66)
  let clipped = log.mark(69, 2, word, setWord)
  #expect(!clipped)
  let marked = log.mark(67, 3, word, setWord)
  #expect(marked)
  #expect(word(0) == 0x8000_0000_0000_0000)
  let undelivered = log.collectWord(1, word, noRange, setWord, wantThree)
  #expect(!undelivered)
  #expect(word(1) == 3)
  let delivered = log.collectWord(1, word, yesRange, setWord, wantThree)
  #expect(delivered)
  #expect(word(1) == 0)
}

@Test
func asynchronousRetirementReleasesOnlyTheExactCompletedShootdownTicket() {
  var space = GuestExtent()
  let mapped = space.map(0, 0, 4096, 4096, 4096, 4096, 3, 3, pin, installPage, noRelease)
  #expect(mapped)
  var begins = 0
  var detaches = 0
  var releases = 0
  var completion: TranslationShootdownCompletion = .pending(1)
  let first = space.retireAsync(
    detach: { _, _ in
      detaches += 1
      return true
    },
    begin: { _, _ in
      begins += 1
      return .pending(1)
    },
    completion: { completion },
    unpin: { _ in releases += 1 })
  #expect(first == .pending)
  #expect(detaches == 1 && begins == 1 && space.pin == 7 && space.phase == .detached)
  #expect(space.shootdownTicket == 1)

  // A poll of the same ticket neither detaches nor begins again and cannot release.
  let pending = space.retireAsync(
    detach: { _, _ in
      detaches += 1
      return true
    },
    begin: { _, _ in
      begins += 1
      return .pending(3)
    },
    completion: { completion },
    unpin: { _ in releases += 1 })
  #expect(pending == .pending && detaches == 1 && begins == 1 && releases == 0)

  // The exact ticket completes the lifecycle exactly once.
  completion = .complete(1)
  let finished = space.retireAsync(
    detach: { _, _ in true }, begin: { _, _ in .failed }, completion: { completion },
    unpin: { _ in releases += 1 })
  #expect(finished == .complete)
  #expect(releases == 1 && space.pin == 0 && space.phase == .empty)
}

@Test
func asynchronousRetirementMismatchedTicketNeverReleasesBacking() {
  var space = GuestExtent()
  let mapped = space.map(0, 0, 4096, 4096, 4096, 4096, 3, 3, pin, installPage, noRelease)
  #expect(mapped)
  var releases = 0
  let pending = space.retireAsync(
    detach: { _, _ in true }, begin: { _, _ in .pending(1) },
    completion: { .idle }, unpin: { _ in releases += 1 })
  #expect(pending == .pending)
  let mismatched = space.retireAsync(
    detach: { _, _ in true }, begin: { _, _ in .failed },
    completion: { .complete(3) }, unpin: { _ in releases += 1 })
  #expect(mismatched == .failed)
  #expect(space.pin == 7 && space.phase == .detached && releases == 0)
}

private final class GuestShootdownFixture {
  let count = 2
  let states: UnsafeMutablePointer<TranslationShootdownCpuState>
  let references: UnsafeMutableBufferPointer<TranslationShootdownCpuReference>
  let coordinatorPointer = UnsafeMutablePointer<TranslationShootdown>.allocate(capacity: 1)

  init?() {
    states = UnsafeMutablePointer<TranslationShootdownCpuState>.allocate(capacity: count)
    references = UnsafeMutableBufferPointer<TranslationShootdownCpuReference>.allocate(capacity: count)
    for cpu in 0..<count {
      states.advanced(by: cpu).initialize(to: TranslationShootdownCpuState())
      references.baseAddress!.advanced(by: cpu).initialize(
        to: TranslationShootdownCpuReference(UnsafePointer(states.advanced(by: cpu))))
    }
    guard let coordinator = TranslationShootdown(cpus: UnsafeBufferPointer(references)) else {
      return nil
    }
    coordinatorPointer.initialize(to: consume coordinator)
  }

  func acknowledge(_ cpu: Int, ticket: UInt64) -> Bool {
    states.advanced(by: cpu).pointee.acknowledge(ticket)
  }

  func deallocate() {
    coordinatorPointer.deinitialize(count: 1)
    coordinatorPointer.deallocate()
    for cpu in 0..<count {
      references.baseAddress!.advanced(by: cpu).deinitialize(count: 1)
      states.advanced(by: cpu).deinitialize(count: 1)
    }
    references.deallocate()
    states.deallocate()
  }
}

@Test func guestRevocationComposesRealShootdownWithExtentRetirement() throws {
  let fixture = try #require(GuestShootdownFixture())
  defer { fixture.deallocate() }
  guard
    let revocation = GuestTranslationRevocation(
      coordinator: UnsafePointer(fixture.coordinatorPointer), contextID: 9, pageSize: 4096)
  else {
    Issue.record("the shootdown composition rejected a power-of-two page size")
    return
  }
  var extent = GuestExtent()
  let mapped = extent.map(0, 0, 4096, 4096, 4096, 4096, 3, 3, pin, installPage, noRelease)
  #expect(mapped)

  var detaches: [(UInt64, UInt64)] = []
  var localInvalidations: [(base: UInt64, size: UInt64, ticket: UInt64)] = []
  var ipis: [(cpu: Int, base: UInt64, size: UInt64, ticket: UInt64)] = []
  var releases = 0
  let residentContext: (Int) -> UInt16? = { cpu in cpu == 0 || cpu == 1 ? 9 : nil }
  let detach: (UInt64, UInt64) -> Bool = { base, size in
    detaches.append((base, size))
    return true
  }
  let broadcast: (UInt64, UInt64, UInt64) -> Bool = { _, _, _ in false }
  let local: (UInt64, UInt64, UInt64) -> Bool = { base, size, ticket in
    localInvalidations.append((base, size, ticket))
    return true
  }
  let ipi: (Int, UInt64, UInt64, UInt64) -> Bool = { cpu, base, size, ticket in
    ipis.append((cpu, base, size, ticket))
    return true
  }
  let unpin: (UInt64) -> Void = { _ in releases += 1 }

  let first = revocation.retirePages(
    &extent, initiatingCpu: 0, broadcastAvailable: false,
    residentContext: residentContext, detach: detach,
    broadcastInvalidate: broadcast, localInvalidate: local, sendIpi: ipi, unpin: unpin)
  #expect(first == .pending)
  let ticket = extent.shootdownTicket
  #expect(ticket != 0)
  #expect(detaches.count == 1 && detaches[0].0 == extent.start && detaches[0].1 == 4096)
  #expect(localInvalidations.count == 1 && localInvalidations[0].ticket == ticket)
  #expect(ipis.count == 1 && ipis[0].cpu == 1 && ipis[0].ticket == ticket)
  #expect(releases == 0 && extent.phase == .detached)

  // Polling the live ticket does not detach or begin again, and IPI delivery
  // alone is not completion evidence.
  let stillPending = revocation.retirePages(
    &extent, initiatingCpu: 0, broadcastAvailable: false,
    residentContext: residentContext, detach: detach,
    broadcastInvalidate: broadcast, localInvalidate: local, sendIpi: ipi, unpin: unpin)
  #expect(stillPending == .pending)
  #expect(detaches.count == 1 && localInvalidations.count == 1 && ipis.count == 1)
  #expect(releases == 0 && extent.pin == 7)

  #expect(fixture.acknowledge(1, ticket: ticket))
  let finished = revocation.retirePages(
    &extent, initiatingCpu: 0, broadcastAvailable: false,
    residentContext: residentContext, detach: detach,
    broadcastInvalidate: broadcast, localInvalidate: local, sendIpi: ipi, unpin: unpin)
  #expect(finished == .complete)
  #expect(releases == 1 && extent.phase == .empty && extent.pin == 0)
}

@Test func guestContextInvalidationWaitsForEveryResidentCPU() throws {
  let fixture = try #require(GuestShootdownFixture())
  defer { fixture.deallocate() }
  guard
    let revocation = GuestTranslationRevocation(
      coordinator: UnsafePointer(fixture.coordinatorPointer), contextID: 4, pageSize: 4096)
  else {
    Issue.record("the shootdown composition rejected a power-of-two page size")
    return
  }

  var broadcastTickets: [UInt64] = []
  var localTickets: [UInt64] = []
  var ipis: [(cpu: Int, ticket: UInt64)] = []
  let start = revocation.invalidateContext(
    initiatingCpu: 0, broadcastAvailable: false,
    residentContext: { cpu in cpu == 0 || cpu == 1 ? 4 : nil },
    broadcastInvalidate: { ticket in
      broadcastTickets.append(ticket)
      return true
    },
    localInvalidate: { ticket in
      localTickets.append(ticket)
      return true
    },
    sendIpi: { cpu, ticket in
      ipis.append((cpu, ticket))
      return true
    })

  guard case .pending(let ticket) = start else {
    Issue.record("a two-CPU context invalidation completed before remote evidence")
    return
  }
  #expect(broadcastTickets.isEmpty)
  #expect(localTickets == [ticket])
  #expect(ipis.count == 1 && ipis[0].cpu == 1 && ipis[0].ticket == ticket)
  #expect(revocation.completion() == .pending(ticket))

  #expect(fixture.acknowledge(1, ticket: ticket))
  #expect(revocation.completion() == .complete(ticket))
}

/// Retirement is a fixed extent state transition plus one coordinator poll:
/// its cost must not grow with the number of prior retirements.
@Test func asynchronousRetirementCostDoesNotGrowWithHistory() {
  func now() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }
  var times: [UInt64] = []
  let batch = 2_000
  var retired = 0
  for _ in 0..<8 {
    let started = now()
    for _ in 0..<batch {
      var space = GuestExtent()
      let mapped = space.map(0, 0, 4096, 4096, 4096, 4096, 3, 3, pin, installPage, noRelease)
  #expect(mapped)
      var completion: TranslationShootdownCompletion = .pending(1)
      let pending = space.retireAsync(
        detach: { _, _ in true }, begin: { _, _ in .pending(1) },
        completion: { completion }, unpin: { _ in })
      completion = .complete(1)
      let finished = space.retireAsync(
        detach: { _, _ in true }, begin: { _, _ in .failed },
        completion: { completion }, unpin: { _ in })
      if pending == .pending && finished == .complete { retired += 1 }
    }
    times.append(now() - started)
  }
  print("guest extent asynchronous retirement batches (ns per \(batch)): \(times)")
  #expect(retired == 8 * batch)
  let early = times[..<4].sorted()[1]
  let late = times[4...].sorted()[1]
  #expect(late <= max(early * 2, 2_000_000))
}
