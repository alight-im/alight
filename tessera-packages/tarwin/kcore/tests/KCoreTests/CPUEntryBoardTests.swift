import Foundation
import KCore
import Testing

private func allocateEntryBoardStorage(
  cpuCount: Int
) -> (pointer: UnsafeMutableRawPointer, buffer: UnsafeMutableRawBufferPointer)? {
  guard let bytes = KernelCPUEntryBoard.storageByteCount(cpuCount: cpuCount)
  else { return nil }
  let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
  return (pointer, UnsafeMutableRawBufferPointer(start: pointer, count: bytes))
}

private func wordBuffer(_ count: Int) -> UnsafeMutableBufferPointer<UInt32> {
  let buffer = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: count)
  buffer.initialize(repeating: UInt32.max)
  return buffer
}

@Test func cpuEntryBoardGeometryAndFormationAreExact() {
  #expect(KernelCPUEntryBoard.storageByteCount(cpuCount: 1) != nil)
  #expect(KernelCPUEntryBoard.storageByteCount(cpuCount: 4096) != nil)
  #expect(KernelCPUEntryBoard.storageByteCount(cpuCount: 0) == nil)
  #expect(KernelCPUEntryBoard.storageByteCount(cpuCount: 4097) == nil)

  guard let allocation = allocateEntryBoardStorage(cpuCount: 3) else {
    Issue.record("valid entry-board geometry refused")
    return
  }
  defer { allocation.pointer.deallocate() }
  guard let board = unsafe KernelCPUEntryBoard(
    storage: allocation.buffer, cpuCount: 3)
  else {
    Issue.record("aligned entry-board storage refused")
    return
  }
  #expect(board.cpuCount == 3)
  #expect(board.phase(cpu: 0) == .inactive)
  #expect(board.status() == KernelCPUEntryBoard.Status(
    expectedCount: 0, securityPublishedCount: 0, enteredCount: 0,
    securityUnpublishedCount: 0, publishedUnenteredCount: 0,
    unenteredCount: 0, unexpectedArrivalCount: 0, complete: true))
  unsafe board.deinitializeSlots()

  let shortBytes = KernelCPUEntryBoard.storageByteCount(cpuCount: 3)! - 1
  let short = UnsafeMutableRawPointer.allocate(byteCount: shortBytes, alignment: 8)
  defer { short.deallocate() }
  let shortStorageRefused = unsafe KernelCPUEntryBoard(
    storage: UnsafeMutableRawBufferPointer(start: short, count: shortBytes),
    cpuCount: 3) == nil
  #expect(shortStorageRefused)

  let misaligned = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 8)
  defer { misaligned.deallocate() }
  let misalignedStorageRefused = unsafe KernelCPUEntryBoard(
    storage: UnsafeMutableRawBufferPointer(start: misaligned + 1, count: 255),
    cpuCount: 3) == nil
  #expect(misalignedStorageRefused)
}


@Test func cpuEntryBoardRefusesMalformedProcessorOperations() {
  guard let allocation = allocateEntryBoardStorage(cpuCount: 2) else {
    Issue.record("entry-board allocation unexpectedly failed")
    return
  }
  defer { allocation.pointer.deallocate() }
  guard let board = unsafe KernelCPUEntryBoard(
    storage: allocation.buffer,
    cpuCount: 2)
  else {
    Issue.record("entry-board formation unexpectedly failed")
    return
  }
  defer { unsafe board.deinitializeSlots() }

  #expect(board.expect(cpu: 1) == .expected)
  for cpu in [UInt32(2), UInt32.max] {
    #expect(board.expect(cpu: cpu) == .malformed)
    #expect(board.cancelExpectation(cpu: cpu) == .malformed)
    #expect(board.publishSecurity(cpu: cpu, evidence: 1) == .malformed)
    #expect(board.enter(cpu: cpu) == .malformed)
    #expect(board.phase(cpu: cpu) == nil)
    #expect(board.securityEvidence(cpu: cpu) == nil)
    #expect(board.unexpectedSecurityEvidence(cpu: cpu) == nil)
    #expect(board.arrivalOrder(cpu: cpu) == nil)
  }
  #expect(board.unexpectedArrivalCount() == 0)
  let status = board.status()
  #expect(status.expectedCount == 1)
  #expect(status.securityUnpublishedCount == 1)
}

@Test func cpuEntryBoardPublishesSecurityBeforeEntryAndExactOrder() {
  guard let allocation = allocateEntryBoardStorage(cpuCount: 3) else {
    Issue.record("entry-board allocation failed")
    return
  }
  defer { allocation.pointer.deallocate() }
  guard let board = unsafe KernelCPUEntryBoard(
    storage: allocation.buffer, cpuCount: 3)
  else {
    Issue.record("entry-board formation failed")
    return
  }
  defer { unsafe board.deinitializeSlots() }

  #expect(board.expect(cpu: 1) == .expected)
  #expect(board.expect(cpu: 1) == .alreadyExpected)
  #expect(board.expect(cpu: 3) == .malformed)
  #expect(board.enter(cpu: 1) == .securityNotPublished)
  #expect(board.securityEvidence(cpu: 1) == nil)
  #expect(board.phase(cpu: 1) == .expected)

  #expect(board.publishSecurity(cpu: 1, evidence: 0x5a) == .published)
  #expect(board.publishSecurity(cpu: 1, evidence: 0xff) == .alreadyPublished)
  #expect(board.securityEvidence(cpu: 1) == 0x5a)
  #expect(board.phase(cpu: 1) == .securityReady)

  #expect(board.enter(cpu: 1) == .entered(order: 1))
  #expect(board.enter(cpu: 1) == .alreadyEntered(order: 1))
  #expect(board.expect(cpu: 1) == .alreadyExpected)
  #expect(board.arrivalOrder(cpu: 1) == 1)
  #expect(board.phase(cpu: 1) == .entered)

  let status = board.status()
  #expect(status.expectedCount == 1)
  #expect(status.securityPublishedCount == 1)
  #expect(status.enteredCount == 1)
  #expect(status.securityUnpublishedCount == 0)
  #expect(status.publishedUnenteredCount == 0)
  #expect(status.unenteredCount == 0)
  #expect(status.complete)

  let output = wordBuffer(1)
  defer { output.deallocate() }
  #expect(unsafe board.copyArrivalOrder(into: output) == 1)
  #expect(output[0] == 1)
  #expect(unsafe board.copyUnentered(into: output) == 0)
  #expect(unsafe board.copySecurityUnpublished(into: output) == 0)
}

@Test func cpuEntryBoardCancellationIsExactAgainstArrival() {
  guard let allocation = allocateEntryBoardStorage(cpuCount: 5) else {
    Issue.record("entry-board allocation failed")
    return
  }
  defer { allocation.pointer.deallocate() }
  guard let board = unsafe KernelCPUEntryBoard(
    storage: allocation.buffer, cpuCount: 5)
  else {
    Issue.record("entry-board formation failed")
    return
  }
  defer { unsafe board.deinitializeSlots() }

  #expect(board.expect(cpu: 1) == .expected)
  #expect(board.expect(cpu: 2) == .expected)
  #expect(board.expect(cpu: 3) == .expected)
  #expect(board.cancelExpectation(cpu: 2) == .cancelled)
  #expect(board.cancelExpectation(cpu: 2) == .notExpected)
  #expect(board.status().expectedCount == 2)

  // A processor that appears after its expectation was withdrawn is terminal
  // unexpected evidence; it cannot be silently admitted by a later scan.
  #expect(board.publishSecurity(cpu: 2, evidence: 0x99) == .unexpected)
  #expect(board.phase(cpu: 2) == .unexpected)
  #expect(board.unexpectedArrivalCount() == 1)
  #expect(board.unexpectedSecurityEvidence(cpu: 2) == 0x99)
  #expect(board.expect(cpu: 2) == .unavailable)

  // Once a real arrival owns the slot, cancellation loses and the original
  // security-first entry path remains authoritative.
  #expect(board.publishSecurity(cpu: 1, evidence: 0x11) == .published)
  #expect(board.cancelExpectation(cpu: 1) == .alreadyArrived)
  #expect(board.enter(cpu: 1) == .entered(order: 1))

  // A cancelled slot can be expected again only by an explicit control-plane
  // decision before the CPU exists; this second expectation is a fresh exact
  // membership, not resurrection of unexpected evidence.
  #expect(board.cancelExpectation(cpu: 3) == .cancelled)
  #expect(board.expect(cpu: 3) == .expected)
  #expect(board.publishSecurity(cpu: 3, evidence: 0x13) == .published)
  #expect(board.enter(cpu: 3) == .entered(order: 2))

  let output = wordBuffer(3)
  defer { output.deallocate() }
  #expect(unsafe board.copyArrivalOrder(into: output) == 2)
  #expect(output[0] == 1 && output[1] == 3)
  #expect(board.status().unexpectedArrivalCount == 1)
}

@Test func cpuEntryBoardUnexpectedArrivalIsTerminalAndExact() {
  guard let allocation = allocateEntryBoardStorage(cpuCount: 4) else {
    Issue.record("entry-board allocation failed")
    return
  }
  defer { allocation.pointer.deallocate() }
  guard let board = unsafe KernelCPUEntryBoard(
    storage: allocation.buffer, cpuCount: 4)
  else {
    Issue.record("entry-board formation failed")
    return
  }
  defer { unsafe board.deinitializeSlots() }

  #expect(board.publishSecurity(cpu: 2, evidence: 0xabc) == .unexpected)
  #expect(board.phase(cpu: 2) == .unexpected)
  #expect(board.unexpectedSecurityEvidence(cpu: 2) == 0xabc)
  #expect(board.enter(cpu: 2) == .unexpected)
  #expect(board.publishSecurity(cpu: 2, evidence: 0xdef) == .unexpected)
  #expect(board.unexpectedSecurityEvidence(cpu: 2) == 0xabc)
  #expect(board.expect(cpu: 2) == .unavailable)
  #expect(board.unexpectedArrivalCount() == 1)

  // A direct entry with no security publication is also unexpected and its
  // zero evidence word means no security proof existed.
  #expect(board.enter(cpu: 3) == .unexpected)
  #expect(board.phase(cpu: 3) == .unexpected)
  #expect(board.unexpectedSecurityEvidence(cpu: 3) == 0)
  #expect(board.unexpectedArrivalCount() == 2)
}

@Test func cpuEntryBoardAccountsMissingSecurityAndEntrySeparately() {
  guard let allocation = allocateEntryBoardStorage(cpuCount: 4) else {
    Issue.record("entry-board allocation failed")
    return
  }
  defer { allocation.pointer.deallocate() }
  guard let board = unsafe KernelCPUEntryBoard(
    storage: allocation.buffer, cpuCount: 4)
  else {
    Issue.record("entry-board formation failed")
    return
  }
  defer { unsafe board.deinitializeSlots() }

  #expect(board.expect(cpu: 1) == .expected)
  #expect(board.expect(cpu: 2) == .expected)
  #expect(board.expect(cpu: 3) == .expected)
  #expect(board.publishSecurity(cpu: 1, evidence: 1) == .published)
  #expect(board.publishSecurity(cpu: 2, evidence: 2) == .published)
  #expect(board.enter(cpu: 2) == .entered(order: 1))

  let status = board.status()
  #expect(status.expectedCount == 3)
  #expect(status.securityPublishedCount == 2)
  #expect(status.enteredCount == 1)
  #expect(status.securityUnpublishedCount == 1)
  #expect(status.publishedUnenteredCount == 1)
  #expect(status.unenteredCount == 2)
  #expect(!status.complete)

  let missingSecurity = wordBuffer(3)
  defer { missingSecurity.deallocate() }
  #expect(unsafe board.copySecurityUnpublished(into: missingSecurity) == 1)
  #expect(missingSecurity[0] == 3)

  let unentered = wordBuffer(3)
  defer { unentered.deallocate() }
  #expect(unsafe board.copyUnentered(into: unentered) == 2)
  #expect(unentered[0] == 1 && unentered[1] == 3)

  let short = wordBuffer(1)
  defer { short.deallocate() }
  #expect(unsafe board.copySecurityUnpublished(into: short) == nil)
  #expect(unsafe board.copyUnentered(into: short) == nil)
  #expect(short[0] == UInt32.max)
}

@Test func cpuEntryBoardDeadlineWaitReportsExpiryAndCompletion() {
  guard let allocation = allocateEntryBoardStorage(cpuCount: 3) else {
    Issue.record("entry-board allocation failed")
    return
  }
  defer { allocation.pointer.deallocate() }
  guard let board = unsafe KernelCPUEntryBoard(
    storage: allocation.buffer, cpuCount: 3)
  else {
    Issue.record("entry-board formation failed")
    return
  }
  defer { unsafe board.deinitializeSlots() }

  #expect(board.expect(cpu: 1) == .expected)
  #expect(board.expect(cpu: 2) == .expected)
  #expect(board.publishSecurity(cpu: 1, evidence: 1) == .published)
  #expect(board.enter(cpu: 1) == .entered(order: 1))

  var expiredPauses = 0
  let expired = board.waitForEntries {
    expiredPauses += 1
    return false
  }
  #expect(expired.expired)
  #expect(expired.probes == 1)
  #expect(expiredPauses == 1)
  #expect(expired.status.enteredCount == 1)
  #expect(expired.status.unenteredCount == 1)
  #expect(!expired.status.complete)

  #expect(board.publishSecurity(cpu: 2, evidence: 2) == .published)
  #expect(board.enter(cpu: 2) == .entered(order: 2))
  var completedPauses = 0
  let complete = board.waitForEntries {
    completedPauses += 1
    return true
  }
  #expect(!complete.expired)
  #expect(complete.probes == 0)
  #expect(completedPauses == 0)
  #expect(complete.status.complete)
  #expect(complete.status.enteredCount == 2)
}

private final class EntryBoardHarness: @unchecked Sendable {
  let cpuCount: Int
  let storagePointer: UnsafeMutableRawPointer
  let board: KernelCPUEntryBoard
  let orders: UnsafeMutablePointer<UInt64>
  let failures: UnsafeMutablePointer<UInt32>
  let publications: UnsafeMutablePointer<UInt32>
  let entries: UnsafeMutablePointer<UInt32>

  init?(cpuCount: Int) {
    self.cpuCount = cpuCount
    guard let bytes = KernelCPUEntryBoard.storageByteCount(cpuCount: cpuCount)
    else { return nil }
    storagePointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    let storage = UnsafeMutableRawBufferPointer(start: storagePointer, count: bytes)
    guard let board = unsafe KernelCPUEntryBoard(storage: storage, cpuCount: cpuCount)
    else { return nil }
    self.board = board
    orders = UnsafeMutablePointer<UInt64>.allocate(capacity: cpuCount)
    failures = UnsafeMutablePointer<UInt32>.allocate(capacity: cpuCount)
    publications = UnsafeMutablePointer<UInt32>.allocate(capacity: cpuCount)
    entries = UnsafeMutablePointer<UInt32>.allocate(capacity: cpuCount)
    orders.initialize(repeating: 0, count: cpuCount)
    failures.initialize(repeating: 0, count: cpuCount)
    publications.initialize(repeating: 0, count: cpuCount)
    entries.initialize(repeating: 0, count: cpuCount)
  }

  func destroy() {
    unsafe board.deinitializeSlots()
    storagePointer.deallocate()
    orders.deallocate()
    failures.deallocate()
    publications.deallocate()
    entries.deallocate()
  }
}

/// Secondary entry publications race on independent threads. Every CPU must
/// pass through security publication exactly once, receive one contiguous
/// arrival ticket, and appear in the copied order at the inverse position of
/// its own ticket.
@Test func cpuEntryBoardConcurrentArrivalsHaveExactUniqueOrder() {
  let cpuCount = 12
  let rounds = 10
  for _ in 0..<rounds {
    guard let harness = EntryBoardHarness(cpuCount: cpuCount) else {
      Issue.record("entry-board harness formation failed")
      return
    }
    let shared = harness
    for cpu in 1..<cpuCount {
      #expect(shared.board.expect(cpu: UInt32(cpu)) == .expected)
    }

    let group = DispatchGroup()
    for cpu in 1..<cpuCount {
      group.enter()
      Thread.detachNewThread {
        defer { group.leave() }
        let token = UInt64(0x1000 + cpu)
        guard shared.board.publishSecurity(cpu: UInt32(cpu), evidence: token) == .published else {
          shared.failures[cpu] = 1
          return
        }
        switch shared.board.enter(cpu: UInt32(cpu)) {
        case .entered(let order):
          shared.orders[cpu] = order
        default:
          shared.failures[cpu] = 2
        }
      }
    }
    group.wait()

    var seen: [UInt64: UInt32] = [:]
    for cpu in 1..<cpuCount {
      #expect(shared.failures[cpu] == 0)
      #expect(shared.board.securityEvidence(cpu: UInt32(cpu)) == UInt64(0x1000 + cpu))
      let order = shared.orders[cpu]
      #expect(order != 0)
      #expect(seen[order] == nil)
      seen[order] = UInt32(cpu)
    }
    #expect(seen.count == cpuCount - 1)
    for order in 1..<UInt64(cpuCount) {
      #expect(seen[order] != nil)
    }

    let output = wordBuffer(cpuCount)
    defer { output.deallocate() }
    #expect(unsafe shared.board.copyArrivalOrder(into: output) == cpuCount - 1)
    for order in 1..<cpuCount {
      #expect(output[order - 1] == seen[UInt64(order)])
    }
    #expect(shared.board.status().complete)
    harness.destroy()
  }
}



/// Two processors cannot both own the same security-publication transition.
/// The loser may observe either the finite in-progress transition or the
/// completed publication, but exactly one publisher stores the evidence.
@Test func cpuEntryBoardConcurrentSecurityPublicationHasExactlyOneOwner() {
  for _ in 0..<50 {
    guard let harness = EntryBoardHarness(cpuCount: 2) else {
      Issue.record("entry-board security-race harness formation failed")
      return
    }
    let shared = harness
    #expect(shared.board.expect(cpu: 1) == .expected)
    let group = DispatchGroup()
    for publisher in 0..<2 {
      group.enter()
      Thread.detachNewThread {
        defer { group.leave() }
        switch shared.board.publishSecurity(cpu: 1, evidence: 0x71) {
        case .published: shared.publications[publisher] = 1
        case .alreadyPublished: shared.publications[publisher] = 2
        case .securityInProgress: shared.publications[publisher] = 3
        default: shared.publications[publisher] = 9
        }
      }
    }
    group.wait()

    let winners = (shared.publications[0] == 1 ? 1 : 0) + (shared.publications[1] == 1 ? 1 : 0)
    #expect(winners == 1)
    for publisher in 0..<2 where shared.publications[publisher] != 1 {
      #expect(shared.publications[publisher] == 2 || shared.publications[publisher] == 3)
    }
    #expect(shared.board.securityEvidence(cpu: 1) == 0x71)
    #expect(shared.board.enter(cpu: 1) == .entered(order: 1))
    harness.destroy()
  }
}


/// Two entry publications for one expected processor likewise have exactly
/// one finite transition owner. The loser either observes that transition or
/// the completed order; both outcomes carry one machine-wide ticket.
@Test func cpuEntryBoardConcurrentEntryHasExactlyOneOrderOwner() {
  for _ in 0..<50 {
    guard let harness = EntryBoardHarness(cpuCount: 2) else {
      Issue.record("entry-board entry-race harness formation failed")
      return
    }
    let shared = harness
    #expect(shared.board.expect(cpu: 1) == .expected)
    #expect(shared.board.publishSecurity(cpu: 1, evidence: 0x81) == .published)
    let group = DispatchGroup()
    for publisher in 0..<2 {
      group.enter()
      Thread.detachNewThread {
        defer { group.leave() }
        switch shared.board.enter(cpu: 1) {
        case .entered(let order):
          shared.entries[publisher] = 1
          shared.orders[publisher] = order
        case .alreadyEntered(let order):
          shared.entries[publisher] = 2
          shared.orders[publisher] = order
        case .entryInProgress:
          shared.entries[publisher] = 3
        default:
          shared.entries[publisher] = 9
        }
      }
    }
    group.wait()

    let winners = (shared.entries[0] == 1 ? 1 : 0) + (shared.entries[1] == 1 ? 1 : 0)
    #expect(winners == 1)
    for publisher in 0..<2 {
      switch shared.entries[publisher] {
      case 1:
        #expect(shared.orders[publisher] == 1)
      case 2:
        #expect(shared.orders[publisher] == 1)
      case 3:
        #expect(shared.orders[publisher] == 0)
      default:
        Issue.record("initialized entry race gave an impossible publication")
      }
    }
    #expect(shared.board.arrivalOrder(cpu: 1) == 1)
    harness.destroy()
  }
}

/// Unexpected publication is terminal exactly once even when processors race
/// to report it. Neither reporter may overwrite the winner's evidence or
/// produce a second machine-arrival count.
@Test func cpuEntryBoardConcurrentUnexpectedPublicationIsTerminalExactlyOnce() {
  for _ in 0..<50 {
    guard let harness = EntryBoardHarness(cpuCount: 2) else {
      Issue.record("entry-board unexpected-race harness formation failed")
      return
    }
    let shared = harness
    let group = DispatchGroup()
    for publisher in 0..<2 {
      group.enter()
      Thread.detachNewThread {
        defer { group.leave() }
        let evidence = UInt64(0x91 + publisher)
        shared.publications[publisher] =
          shared.board.publishSecurity(cpu: 1, evidence: evidence) == .unexpected ? 1 : 9
      }
    }
    group.wait()

    #expect(shared.publications[0] == 1)
    #expect(shared.publications[1] == 1)
    #expect(shared.board.unexpectedArrivalCount() == 1)
    let evidence = shared.board.unexpectedSecurityEvidence(cpu: 1)
    #expect(evidence == 0x91 || evidence == 0x92)
    #expect(shared.board.enter(cpu: 1) == .unexpected)
    #expect(shared.board.publishSecurity(cpu: 1, evidence: 0x93) == .unexpected)
    #expect(shared.board.unexpectedArrivalCount() == 1)
    harness.destroy()
  }
}

/// Cancellation and arrival linearize on the slot compare-exchange. Repeated
/// races must never produce the incoherent pair in which cancellation claims
/// the CPU never arrived while the CPU's ordinary security-first entry also
/// succeeds, nor the reverse pair in which arrival is authoritative but the
/// expectation disappeared.
@Test func cpuEntryBoardCancellationArrivalRaceHasOneExactWinner() {
  for _ in 0..<100 {
    guard let harness = EntryBoardHarness(cpuCount: 2) else {
      Issue.record("entry-board race harness formation failed")
      return
    }
    let shared = harness
    #expect(shared.board.expect(cpu: 1) == .expected)

    let group = DispatchGroup()
    group.enter()
    Thread.detachNewThread {
      defer { group.leave() }
      switch shared.board.publishSecurity(cpu: 1, evidence: 0x51) {
      case .published: shared.publications[1] = 1
      case .unexpected: shared.publications[1] = 2
      default: shared.publications[1] = 9
      }
      switch shared.board.enter(cpu: 1) {
      case .entered(let order):
        shared.entries[1] = 1
        shared.orders[1] = order
      case .unexpected:
        shared.entries[1] = 2
      case .securityNotPublished:
        shared.entries[1] = 3
      default:
        shared.entries[1] = 9
      }
    }

    let cancellation = shared.board.cancelExpectation(cpu: 1)
    group.wait()
    switch cancellation {
    case .cancelled:
      #expect(shared.publications[1] == 2)
      #expect(shared.entries[1] == 2)
      #expect(shared.orders[1] == 0)
      #expect(shared.board.unexpectedArrivalCount() == 1)
    case .alreadyArrived:
      #expect(shared.publications[1] == 1)
      #expect(shared.entries[1] == 1)
      #expect(shared.orders[1] == 1)
      #expect(shared.board.unexpectedArrivalCount() == 0)
    default:
      Issue.record("initialized expectation gave an impossible cancellation")
    }
    harness.destroy()
  }
}


/// Copying order while an entry publication races may answer before the
/// entry, refuse the unstable ticket interval, or answer after it. It may
/// never invent a second order, tear the CPU identity, or mutate output on
/// refusal.
@Test func cpuEntryBoardOrderCopyDuringConcurrentEntryIsNeverTorn() {
  for _ in 0..<30 {
    guard let harness = EntryBoardHarness(cpuCount: 2) else {
      Issue.record("entry-board copy-race harness formation failed")
      return
    }
    let shared = harness
    #expect(shared.board.expect(cpu: 1) == .expected)
    #expect(shared.board.publishSecurity(cpu: 1, evidence: 91) == .published)

    let group = DispatchGroup()
    group.enter()
    Thread.detachNewThread {
      defer { group.leave() }
      _ = shared.board.enter(cpu: 1)
    }

    let output = wordBuffer(2)
    var torn = false
    var refusalMutated = false
    for _ in 0..<1_000 {
      output[0] = UInt32.max
      output[1] = UInt32.max
      if let count = unsafe shared.board.copyArrivalOrder(into: output) {
        if count == 0 {
          if output[0] != UInt32.max || output[1] != UInt32.max { torn = true }
        } else if count == 1 {
          if output[0] != 1 { torn = true }
        } else {
          torn = true
        }
      } else {
        if output[0] != UInt32.max || output[1] != UInt32.max { refusalMutated = true }
      }
    }
    group.wait()
    output.deallocate()

    #expect(!torn)
    #expect(!refusalMutated)
    let final = wordBuffer(2)
    defer { final.deallocate() }
    #expect(unsafe shared.board.copyArrivalOrder(into: final) == 1)
    #expect(final[0] == 1)
    harness.destroy()
  }
}

/// A remote CPU can arrive while the boot control plane waits. The bounded
/// wait must observe the memory publication rather than requiring a separate
/// signal or completion callback.
@Test func cpuEntryBoardWaitObservesConcurrentMemoryPublication() {
  guard let harness = EntryBoardHarness(cpuCount: 2) else {
    Issue.record("entry-board harness formation failed")
    return
  }
  defer { harness.destroy() }
  let shared = harness
  #expect(shared.board.expect(cpu: 1) == .expected)

  let group = DispatchGroup()
  group.enter()
  Thread.detachNewThread {
    defer { group.leave() }
    Thread.sleep(forTimeInterval: 0.005)
    _ = shared.board.publishSecurity(cpu: 1, evidence: 77)
    _ = shared.board.enter(cpu: 1)
  }

  var pauses = 0
  let report = shared.board.waitForEntries {
    pauses += 1
    Thread.sleep(forTimeInterval: 0.0002)
    return pauses < 500
  }
  group.wait()
  #expect(!report.expired)
  #expect(report.status.complete)
  #expect(report.status.enteredCount == 1)
  #expect(shared.board.arrivalOrder(cpu: 1) == 1)
}

/// Status and order-copy scans read the compact expectation list, not every
/// unused slot of the machine. A fixed small expected population must stay
/// flat when the logical CPU namespace grows from a small machine to the
/// Tarwin machine limit.
@Test func cpuEntryBoardScanCostFollowsExpectedPopulationNotMachineWidth() {
  let clock = ContinuousClock()

  func cost(cpuCount: Int, rounds: Int) -> Double {
    guard let allocation = allocateEntryBoardStorage(cpuCount: cpuCount),
      let board = unsafe KernelCPUEntryBoard(
        storage: allocation.buffer, cpuCount: cpuCount)
    else {
      Issue.record("entry-board scale formation failed")
      return .infinity
    }
    defer {
      unsafe board.deinitializeSlots()
      allocation.pointer.deallocate()
    }
    for cpu in 0..<16 {
      #expect(board.expect(cpu: UInt32(cpu)) == .expected)
    }
    for cpu in 0..<8 {
      #expect(board.publishSecurity(cpu: UInt32(cpu), evidence: UInt64(cpu)) == .published)
      guard case .entered = board.enter(cpu: UInt32(cpu)) else {
        Issue.record("entry-board scale entry refused")
        return .infinity
      }
    }
    let output = wordBuffer(16)
    defer { output.deallocate() }

    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          let status = board.status()
          let orderCopied = unsafe board.copyArrivalOrder(into: output) != nil
          if status.expectedCount != 16 || !orderCopied {
            Issue.record("entry-board scale scan failed")
            return
          }
        }
      }
      best = min(best, Double(elapsed.components.seconds) * 1e9
        + Double(elapsed.components.attoseconds) / 1e9)
    }
    return best / Double(rounds)
  }

  let small = cost(cpuCount: 64, rounds: 20_000)
  let large = cost(cpuCount: 4_096, rounds: 4_000)
  print("cpu-entry scan: \(small) ns on 64 CPUs, \(large) ns on 4096 CPUs")
  #expect(large < small * 20 + 400)
}
