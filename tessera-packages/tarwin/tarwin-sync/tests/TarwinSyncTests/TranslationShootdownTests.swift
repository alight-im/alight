import XCTest
@testable import TarwinSync

private final class ShootdownFixture {
  let count: Int
  let states: UnsafeMutablePointer<TranslationShootdownCpuState>
  let references: UnsafeMutableBufferPointer<TranslationShootdownCpuReference>
  let targetScratch: UnsafeMutableBufferPointer<Int>

  init(_ count: Int) {
    self.count = count
    states = UnsafeMutablePointer<TranslationShootdownCpuState>.allocate(capacity: count)
    references = UnsafeMutableBufferPointer<TranslationShootdownCpuReference>.allocate(capacity: count)
    targetScratch = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
    targetScratch.initialize(repeating: -1)
    for i in 0..<count {
      states.advanced(by: i).initialize(to: TranslationShootdownCpuState())
      references.baseAddress!.advanced(by: i).initialize(
        to: TranslationShootdownCpuReference(UnsafePointer(states.advanced(by: i))))
    }
  }

  var buffer: UnsafeBufferPointer<TranslationShootdownCpuReference> {
    UnsafeBufferPointer(references)
  }

  func acknowledge(_ cpu: Int, ticket: UInt64) -> Bool {
    states.advanced(by: cpu).pointee.acknowledge(ticket)
  }

  func requested(_ cpu: Int) -> UInt64 {
    states.advanced(by: cpu).pointee.requestedTicket()
  }

  func completed(_ cpu: Int) -> UInt64 {
    states.advanced(by: cpu).pointee.completedTicket()
  }

  func deallocate() {
    for i in 0..<count {
      references.baseAddress!.advanced(by: i).deinitialize(count: 1)
      states.advanced(by: i).deinitialize(count: 1)
    }
    targetScratch.deinitialize()
    targetScratch.deallocate()
    references.deallocate()
    states.deallocate()
  }
}

final class TranslationShootdownTests: XCTestCase {
  func testBroadcastInvalidatesWithoutPerCpuIPIs() {
    let fixture = ShootdownFixture(4)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(cpus: fixture.buffer, targetScratch: fixture.targetScratch) else {
      XCTFail("shootdown")
      return
    }
    var broadcasts: [UInt64] = []
    var locals: [UInt64] = []
    var ipis: [Int] = []
    let result = shootdown.begin(
      initiatingCpu: 0,
      broadcastAvailable: true,
      isTarget: { $0 == 0 || $0 == 2 },
      broadcastInvalidate: { ticket in
        broadcasts.append(ticket)
        return true
      },
      localInvalidate: { ticket in
        locals.append(ticket)
        return true
      },
      sendIpi: { cpu, _ in
        ipis.append(cpu)
        return true
      })
    guard case .complete(let ticket) = result else {
      XCTFail("result \(result)")
      return
    }
    XCTAssertEqual(broadcasts, [ticket])
    XCTAssertEqual(locals, [])
    XCTAssertEqual(ipis, [])
    XCTAssertEqual(fixture.completed(2), ticket)
    var spuriousInvalidations = 0
    XCTAssertEqual(
      shootdown.serveTarget(on: 2, invalidate: { _ in
        spuriousInvalidations += 1
        return true
      }), .none)
    XCTAssertEqual(spuriousInvalidations, 0)
    XCTAssertEqual(shootdown.completion(), .idle)
  }

  func testOnlyInitiatingCpuUsesLocalInvalidationEvenWhenBroadcastExists() {
    let fixture = ShootdownFixture(2)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(cpus: fixture.buffer, targetScratch: fixture.targetScratch) else {
      XCTFail("shootdown")
      return
    }
    var broadcasts: [UInt64] = []
    var locals: [UInt64] = []
    let result = shootdown.begin(
      initiatingCpu: 1,
      broadcastAvailable: true,
      isTarget: { $0 == 1 },
      broadcastInvalidate: { ticket in
        broadcasts.append(ticket)
        return true
      },
      localInvalidate: { ticket in
        locals.append(ticket)
        return true
      },
      sendIpi: { _, _ in true })
    guard case .complete(let ticket) = result else {
      XCTFail("result \(result)")
      return
    }
    XCTAssertEqual(locals, [ticket])
    XCTAssertEqual(broadcasts, [])
  }

  func testDuplicateCpuMailboxesAndInvalidInitiatorAreRejected() {
    let fixture = ShootdownFixture(2)
    defer { fixture.deallocate() }
    let duplicate = UnsafeMutableBufferPointer<TranslationShootdownCpuReference>.allocate(capacity: 2)
    defer {
      duplicate.deinitialize()
      duplicate.deallocate()
    }
    for i in 0..<2 {
      duplicate.baseAddress!.advanced(by: i).initialize(
        to: TranslationShootdownCpuReference(UnsafePointer(fixture.states)))
    }
    var duplicateAccepted = false
    if TranslationShootdown(
      cpus: UnsafeBufferPointer(duplicate), targetScratch: fixture.targetScratch) != nil
    { duplicateAccepted = true }
    XCTAssertFalse(duplicateAccepted)
    guard let shootdown = TranslationShootdown(cpus: fixture.buffer, targetScratch: fixture.targetScratch) else {
      XCTFail("shootdown")
      return
    }
    XCTAssertEqual(
      shootdown.begin(
        initiatingCpu: 2,
        broadcastAvailable: true,
        isTarget: { _ in true },
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true }),
      .invalid)
  }

  func testIpiCompletionWaitsForEveryTargetAcknowledgment() {
    let fixture = ShootdownFixture(4)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(cpus: fixture.buffer, targetScratch: fixture.targetScratch) else {
      XCTFail("shootdown")
      return
    }
    var locals: [UInt64] = []
    var ipis: [Int] = []
    let result = shootdown.begin(
      initiatingCpu: 0,
      broadcastAvailable: false,
      isTarget: { $0 == 0 || $0 == 2 || $0 == 3 },
      broadcastInvalidate: { _ in true },
      localInvalidate: { ticket in
        locals.append(ticket)
        return true
      },
      sendIpi: { cpu, _ in
        ipis.append(cpu)
        return true
      })
    guard case .pending(let ticket) = result else {
      XCTFail("result \(result)")
      return
    }
    XCTAssertEqual(locals, [ticket])
    XCTAssertEqual(ipis, [2, 3])
    XCTAssertEqual(shootdown.completion(), .pending(ticket))
    XCTAssertFalse(fixture.acknowledge(2, ticket: ticket + 2))
    XCTAssertTrue(fixture.acknowledge(2, ticket: ticket))
    XCTAssertEqual(shootdown.completion(), .pending(ticket))
    XCTAssertTrue(fixture.acknowledge(3, ticket: ticket))
    XCTAssertEqual(shootdown.completion(), .complete(ticket))
    XCTAssertEqual(shootdown.completion(), .idle)

    let second = shootdown.begin(
      initiatingCpu: 0,
      broadcastAvailable: true,
      isTarget: { _ in false },
      broadcastInvalidate: { _ in true },
      localInvalidate: { _ in true },
      sendIpi: { _, _ in true })
    guard case .complete(let secondTicket) = second else {
      XCTFail("second \(second)")
      return
    }
    XCTAssertNotEqual(secondTicket, ticket)
  }

  func testBusyAndFailureReturnToIdleWithoutClaimingCompletion() {
    let fixture = ShootdownFixture(3)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(cpus: fixture.buffer, targetScratch: fixture.targetScratch) else {
      XCTFail("shootdown")
      return
    }
    let first = shootdown.begin(
      initiatingCpu: 0,
      broadcastAvailable: false,
      isTarget: { $0 != 1 },
      broadcastInvalidate: { _ in true },
      localInvalidate: { _ in true },
      sendIpi: { _, _ in true })
    guard case .pending = first else {
      XCTFail("first \(first)")
      return
    }
    XCTAssertEqual(
      shootdown.begin(
        initiatingCpu: 0,
        broadcastAvailable: true,
        isTarget: { _ in true },
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true }),
      .busy)

    XCTAssertTrue(fixture.acknowledge(2, ticket: {
      guard case .pending(let ticket) = first else { return 0 }
      return ticket
    }()))
    XCTAssertEqual(shootdown.completion(), {
      guard case .pending(let ticket) = first else { return .idle }
      return .complete(ticket)
    }())

    var sendCount = 0
    let failed = shootdown.begin(
      initiatingCpu: 0,
      broadcastAvailable: false,
      isTarget: { $0 == 2 },
      broadcastInvalidate: { _ in true },
      localInvalidate: { _ in true },
      sendIpi: { _, _ in
        sendCount += 1
        return false
      })
    XCTAssertEqual(failed, .failed)
    XCTAssertEqual(sendCount, 1)
    XCTAssertEqual(shootdown.completion(), .idle)

    let broadcastFailed = shootdown.begin(
      initiatingCpu: 0,
      broadcastAvailable: true,
      isTarget: { $0 == 0 || $0 == 2 },
      broadcastInvalidate: { _ in false },
      localInvalidate: { _ in true },
      sendIpi: { _, _ in true })
    XCTAssertEqual(broadcastFailed, .failed)
    XCTAssertEqual(shootdown.completion(), .idle)
  }

  /// A failed start returns no ticket to the caller, so leaving its target
  /// mailboxes servable would make later CPUs do work for a generation the
  /// memory owner was told never began. The unpublished reservation therefore
  /// withdraws the exact ticket before admitting the repair generation.
  func testFailedIpiStartWithdrawsUnpublishedTargetRequestsBeforeRetry() {
    let fixture = ShootdownFixture(4)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    let targets = [0, 1, 2]
    var delivered: [(cpu: Int, ticket: UInt64)] = []
    let failed = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { cpu, ticket in
          delivered.append((cpu, ticket))
          return cpu == 1
        })
    }
    XCTAssertEqual(failed, .failed)
    XCTAssertEqual(delivered.map(\.cpu), [1, 2])
    guard let ticket = delivered.first?.ticket else { return XCTFail("no ticket") }
    for cpu in [0, 1, 2] {
      XCTAssertEqual(fixture.requested(cpu), ticket + 1)
      var spuriousInvalidations = 0
      XCTAssertEqual(
        shootdown.serveTarget(on: cpu, invalidate: { _ in
          spuriousInvalidations += 1
          return true
        }), .none)
      XCTAssertEqual(spuriousInvalidations, 0)
    }
    XCTAssertEqual(shootdown.completion(), .idle)

    let retry = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
    }
    guard case .pending(let retryTicket) = retry else {
      XCTFail("retry \(retry)")
      return
    }
    XCTAssertGreaterThan(retryTicket, ticket)
    XCTAssertEqual(fixture.requested(2), retryTicket)
    XCTAssertFalse(fixture.acknowledge(2, ticket: ticket))
    XCTAssertTrue(fixture.acknowledge(1, ticket: retryTicket))
    XCTAssertTrue(fixture.acknowledge(2, ticket: retryTicket))
    XCTAssertEqual(shootdown.completion(), .complete(retryTicket))
  }

  /// The broadcast failure edge is the same unpublished-start contract even
  /// though no individual IPI was accepted: publication into target mailboxes
  /// happened first and must be withdrawn exactly.
  func testFailedBroadcastStartWithdrawsEveryUnpublishedTargetRequest() {
    let fixture = ShootdownFixture(3)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    let targets = [0, 2]
    var broadcastTicket: UInt64?
    let failed = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: true,
        broadcastInvalidate: { ticket in
          broadcastTicket = ticket
          return false
        },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
    }
    XCTAssertEqual(failed, .failed)
    guard let ticket = broadcastTicket else { return XCTFail("broadcast not attempted") }
    XCTAssertEqual(fixture.requested(0), ticket + 1)
    XCTAssertEqual(fixture.requested(2), ticket + 1)
    var spuriousInvalidations = 0
    XCTAssertEqual(
      shootdown.serveTarget(on: 2, invalidate: { _ in
        spuriousInvalidations += 1
        return true
      }), .none)
    XCTAssertEqual(spuriousInvalidations, 0)
    XCTAssertEqual(shootdown.completion(), .idle)
  }

  func testExplicitTargetsAreCopiedAndCompletionFollowsThem() {
    let fixture = ShootdownFixture(6)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    var indexes = [2, 4]
    var ipis: [Int] = []
    let result = indexes.withUnsafeBufferPointer { targets in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targets,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { cpu, _ in
          ipis.append(cpu)
          return true
        })
    }
    guard case .pending(let ticket) = result else {
      XCTFail("result \(result)")
      return
    }
    XCTAssertEqual(ipis, [2, 4])
    indexes[0] = 3  // The input was copied; editing it must not edit the generation.
    XCTAssertEqual(shootdown.completion(), .pending(ticket))
    XCTAssertTrue(fixture.acknowledge(2, ticket: ticket))
    XCTAssertEqual(shootdown.completion(), .pending(ticket))
    XCTAssertTrue(fixture.acknowledge(4, ticket: ticket))
    XCTAssertEqual(shootdown.completion(), .complete(ticket))

    indexes = [1, 6]
    let invalid = indexes.withUnsafeBufferPointer { targets in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targets,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
    }
    XCTAssertEqual(invalid, .invalid)
    XCTAssertEqual(shootdown.completion(), .idle)
  }

  /// Abandonment is the memory owner's bounded recovery from a target that
  /// cannot finish service. It withdraws only the published ticket, keeps
  /// stale invalidation work from satisfying a retry, and admits that retry.
  func testAbandoningPublishedShootdownCancelsOnlyItsTicketAndAdmitsRepair() {
    let fixture = ShootdownFixture(3)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    let targets = [0, 2]
    let result = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
    }
    guard case .pending(let ticket) = result else {
      XCTFail("result \(result)")
      return
    }

    XCTAssertEqual(shootdown.abandon(), .abandoned(ticket: ticket, unacknowledged: 1))
    XCTAssertEqual(fixture.requested(2), ticket + 1)
    XCTAssertFalse(fixture.acknowledge(2, ticket: ticket))
    XCTAssertEqual(shootdown.completion(), .idle)
    XCTAssertEqual(shootdown.abandon(), .idle)
    var spuriousInvalidations = 0
    XCTAssertEqual(
      shootdown.serveTarget(on: 2, invalidate: { _ in
        spuriousInvalidations += 1
        return true
      }), .none)
    XCTAssertEqual(spuriousInvalidations, 0)

    let retry = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
    }
    guard case .pending(let retryTicket) = retry else {
      XCTFail("retry \(retry)")
      return
    }
    XCTAssertGreaterThan(retryTicket, ticket)
    XCTAssertEqual(fixture.requested(2), retryTicket)
    XCTAssertFalse(fixture.acknowledge(2, ticket: ticket))
    XCTAssertEqual(
      shootdown.serveTarget(on: 2, invalidate: { _ in true }),
      .acknowledged(ticket: retryTicket))
    XCTAssertEqual(shootdown.completion(), .complete(retryTicket))
  }

  /// If the last acknowledgment arrives before abandonment's evidence
  /// snapshot, the generation really is complete and recovery must not throw
  /// that evidence away.
  func testAbandonmentAfterEveryAcknowledgmentCompletesInsteadOfDiscardingEvidence() {
    let fixture = ShootdownFixture(3)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    let targets = [0, 2]
    let result = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
    }
    guard case .pending(let ticket) = result else {
      XCTFail("result \(result)")
      return
    }
    XCTAssertTrue(fixture.acknowledge(2, ticket: ticket))
    XCTAssertEqual(shootdown.abandon(), .complete(ticket))
    XCTAssertEqual(shootdown.completion(), .idle)

    let empty: [Int] = []
    let next = empty.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
    }
    guard case .complete(let nextTicket) = next else {
      XCTFail("next \(next)")
      return
    }
    XCTAssertGreaterThan(nextTicket, ticket)
  }

  /// Interrupt-safe abandonment keeps cancellation inside the masked gate
  /// edge: once interrupts are restored, no stale target service may still
  /// find the abandoned ticket servable.
  func testAbandonInterruptsCancelsBeforeRestoring() {
    let fixture = ShootdownFixture(3)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    let targets = [2]
    let result = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
    }
    guard case .pending(let ticket) = result else {
      XCTFail("result \(result)")
      return
    }
    var events: [String] = []
    let outcome = shootdown.abandonInterrupts(
      mask: {
        events.append("mask")
        return 37
      },
      restore: { token in
        XCTAssertEqual(fixture.requested(2), ticket + 1)
        events.append("restore\(token)")
      })
    XCTAssertEqual(outcome, .abandoned(ticket: ticket, unacknowledged: 1))
    XCTAssertEqual(events, ["mask", "restore37"])
    XCTAssertEqual(shootdown.completion(), .idle)
  }

  /// The active ticket must not become visible while the residency snapshot is
  /// still being captured: a poller then could complete an empty generation.
  func testPollDuringTargetCaptureCannotCompleteUnpublishedGeneration() {
    let fixture = ShootdownFixture(2)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    var nested: TranslationShootdownCompletion?
    let result = shootdown.begin(
      initiatingCpu: 0,
      broadcastAvailable: false,
      isTarget: { cpu in
        if cpu == 0 { nested = shootdown.completion() }
        return cpu == 1
      },
      broadcastInvalidate: { _ in true },
      localInvalidate: { _ in true },
      sendIpi: { _, _ in true })
    guard case .pending(let ticket) = result else {
      XCTFail("result \(result)")
      return
    }
    XCTAssertEqual(nested, .idle)
    XCTAssertEqual(shootdown.completion(), .pending(ticket))
    XCTAssertTrue(fixture.acknowledge(1, ticket: ticket))
    XCTAssertEqual(shootdown.completion(), .complete(ticket))
  }

  /// The interrupt-safe explicit-target form masks exactly the scratch copy
  /// and completion scan, including its terminal ticket transition.
  /// Architecture invalidation and IPI delivery remain outside those gate
  /// sections.
  func testExplicitInterruptFormMasksOnlyGateCriticalSections() {
    let fixture = ShootdownFixture(3)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    var events: [String] = []
    var nextToken: UInt64 = 0
    let mask = {
      nextToken += 1
      events.append("mask\(nextToken)")
      return nextToken
    }
    let restore = { (token: UInt64) in
      events.append("restore\(token)")
    }
    let targets = [0, 2]
    let result = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.beginInterrupts(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in
          events.append("local")
          return true
        },
        sendIpi: { _, _ in
          events.append("ipi")
          return true
        },
        mask: mask,
        restore: restore)
    }
    guard case .pending(let ticket) = result else {
      XCTFail("result \(result)")
      return
    }
    XCTAssertEqual(events, [
      "mask1", "restore1", "local", "ipi", "mask2", "restore2",
    ])

    XCTAssertTrue(fixture.acknowledge(2, ticket: ticket))
    XCTAssertEqual(
      shootdown.completionInterrupts(mask: mask, restore: restore),
      .complete(ticket))
    XCTAssertEqual(Array(events.suffix(2)), ["mask3", "restore3"])
    XCTAssertEqual(
      shootdown.completionInterrupts(mask: mask, restore: restore), .idle)
    XCTAssertEqual(events.count, 8)
  }

  /// Predicate evaluation belongs to memory management and can take its own
  /// locks, so it remains unmasked and outside the shootdown gate even in the
  /// interrupt-safe form. Only the scratch writes and evidence scan mask.
  func testPredicateInterruptFormNeverMasksResidencyEvaluation() {
    let fixture = ShootdownFixture(3)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    var events: [String] = []
    var nextToken: UInt64 = 0
    let result = shootdown.beginInterrupts(
      initiatingCpu: 0,
      broadcastAvailable: false,
      isTarget: { cpu in
        events.append("predicate\(cpu)")
        return cpu != 2
      },
      broadcastInvalidate: { _ in true },
      localInvalidate: { _ in
        events.append("local")
        return true
      },
      sendIpi: { _, _ in
        events.append("ipi")
        return true
      },
      mask: {
        nextToken += 1
        events.append("mask\(nextToken)")
        return nextToken
      },
      restore: { token in
        events.append("restore\(token)")
      })
    guard case .pending = result else {
      XCTFail("result \(result)")
      return
    }
    XCTAssertEqual(events, [
      "predicate0", "mask1", "restore1",
      "predicate1", "mask2", "restore2",
      "predicate2", "local", "ipi", "mask3", "restore3",
    ])
  }

  /// Target service is the complete IPI receiver half: it invalidates the
  /// exact ticket before its acknowledgment can become completion evidence.
  func testTargetServiceInvalidatesBeforeAcknowledgment() {
    let fixture = ShootdownFixture(3)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    var events: [String] = []
    let targets = [0, 2]
    let result = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { ticket in
          events.append("local\(ticket)")
          return true
        },
        sendIpi: { cpu, ticket in
          events.append("ipi\(cpu):\(ticket)")
          return true
        })
    }
    guard case .pending(let ticket) = result else {
      XCTFail("result \(result)")
      return
    }

    let outcome = shootdown.serveTarget(on: 2) { serviceTicket in
      XCTAssertLessThan(fixture.completed(2), serviceTicket)
      events.append("invalidate\(serviceTicket)")
      return true
    }
    XCTAssertEqual(outcome, .acknowledged(ticket: ticket))
    XCTAssertEqual(events, [
      "local\(ticket)", "ipi2:\(ticket)", "invalidate\(ticket)",
    ])
    XCTAssertEqual(shootdown.completion(), .complete(ticket))
  }

  /// A target with no owed ticket does not run architecture invalidation, and
  /// a malformed CPU index is distinct evidence rather than a silent no-op.
  func testTargetServiceWithoutARequestDoesNotInvalidate() {
    let fixture = ShootdownFixture(2)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    var invalidations = 0
    XCTAssertEqual(
      shootdown.serveTarget(on: 1, invalidate: { _ in
        invalidations += 1
        return true
      }), .none)
    XCTAssertEqual(
      shootdown.serveTarget(on: 2, invalidate: { _ in
        invalidations += 1
        return true
      }), .invalid)
    XCTAssertEqual(invalidations, 0)
  }

  /// An architecture refusal is not completion evidence. The same ticket
  /// remains owed and can be served after the machine owner repairs the cause.
  func testTargetServiceFailureLeavesTheTicketOwed() {
    let fixture = ShootdownFixture(3)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    let targets = [2]
    let result = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
    }
    guard case .pending(let ticket) = result else {
      XCTFail("result \(result)")
      return
    }

    var attempts = 0
    XCTAssertEqual(
      shootdown.serveTarget(on: 2, invalidate: { _ in
        attempts += 1
        return false
      }), .invalidationFailed(ticket: ticket))
    XCTAssertEqual(shootdown.completion(), .pending(ticket))
    XCTAssertEqual(
      shootdown.serveTarget(on: 2, invalidate: { _ in
        attempts += 1
        return true
      }), .acknowledged(ticket: ticket))
    XCTAssertEqual(attempts, 2)
    XCTAssertEqual(shootdown.completion(), .complete(ticket))
  }

  /// A retry can supersede an abandoned ticket reentrantly while its target is
  /// inside the architecture invalidation. The stale ticket is explicit
  /// uncertainty and the newer request still has to be served exactly.
  func testTargetServiceReportsASupersededTicketWithoutAcknowledgingRetry() {
    let fixture = ShootdownFixture(3)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    let targets = [2]
    let started = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
    }
    guard case .pending(let abandonedTicket) = started else {
      XCTFail("start \(started)")
      return
    }
    XCTAssertEqual(fixture.requested(2), abandonedTicket)

    var retry: TranslationShootdownStart?
    let outcome = shootdown.serveTarget(on: 2) { serviceTicket in
      guard serviceTicket == abandonedTicket else { return true }
      XCTAssertEqual(
        shootdown.abandon(),
        .abandoned(ticket: abandonedTicket, unacknowledged: 1))
      retry = targets.withUnsafeBufferPointer { targetBuffer in
        unsafe shootdown.begin(
          initiatingCpu: 0,
          targets: targetBuffer,
          broadcastAvailable: false,
          broadcastInvalidate: { _ in true },
          localInvalidate: { _ in true },
          sendIpi: { _, _ in true })
      }
      return true
    }
    XCTAssertEqual(outcome, .superseded(ticket: abandonedTicket))
    guard case .pending(let retryTicket)? = retry else {
      XCTFail("retry \(String(describing: retry))")
      return
    }
    XCTAssertEqual(fixture.requested(2), retryTicket)
    XCTAssertLessThan(fixture.completed(2), retryTicket)
    XCTAssertEqual(shootdown.completion(), .pending(retryTicket))

    XCTAssertEqual(
      shootdown.serveTarget(on: 2, invalidate: { _ in true }),
      .acknowledged(ticket: retryTicket))
    XCTAssertEqual(shootdown.completion(), .complete(retryTicket))
  }

  /// The interrupt-safe receiver masks the complete sample/invalidate/
  /// acknowledge edge and restores only after completion evidence exists.
  func testTargetServiceInterruptsAcknowledgesBeforeRestoring() {
    let fixture = ShootdownFixture(3)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    let targets = [2]
    let result = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
    }
    guard case .pending(let ticket) = result else {
      XCTFail("result \(result)")
      return
    }
    var events: [String] = []
    let outcome = shootdown.serveTargetInterrupts(
      on: 2,
      invalidate: { serviceTicket in
        events.append("invalidate\(serviceTicket)")
        return true
      },
      mask: {
        events.append("mask")
        return 91
      },
      restore: { token in
        events.append("restore\(token)")
        XCTAssertEqual(shootdown.completion(), .complete(ticket))
      })
    XCTAssertEqual(outcome, .acknowledged(ticket: ticket))
    XCTAssertEqual(events, ["mask", "invalidate\(ticket)", "restore91"])
  }

  /// The caller-shaped relaxation hint belongs only to lost coordinator-gate
  /// retries. Explicit and predicate starts, completion polling, abandonment
  /// and their interrupt forms remain silent on uncontended fast paths while
  /// preserving the exact mask token sequence.
  func testShootdownGatePauseIsSilentOnUncontendedFastPaths() {
    let fixture = ShootdownFixture(3)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(
      cpus: fixture.buffer, targetScratch: fixture.targetScratch)
    else {
      XCTFail("shootdown")
      return
    }
    var pauses = 0
    let pause = { pauses += 1 }
    let targets = [2]
    let started = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.begin(
        pause: pause,
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
    }
    guard case .pending(let ticket) = started else {
      XCTFail("start \(started)")
      return
    }
    XCTAssertEqual(shootdown.completion(pause: pause), .pending(ticket))
    XCTAssertEqual(
      shootdown.abandon(pause: pause),
      .abandoned(ticket: ticket, unacknowledged: 1))

    let completed = shootdown.begin(
      pause: pause,
      initiatingCpu: 0,
      broadcastAvailable: true,
      isTarget: { $0 == 0 || $0 == 2 },
      broadcastInvalidate: { _ in true },
      localInvalidate: { _ in true },
      sendIpi: { _, _ in true })
    guard case .complete = completed else {
      XCTFail("broadcast completion \(completed)")
      return
    }

    var nextToken: UInt64 = 0
    var restored: [UInt64] = []
    let interruptStarted = targets.withUnsafeBufferPointer { targetBuffer in
      unsafe shootdown.beginInterrupts(
        pause: pause,
        initiatingCpu: 0,
        targets: targetBuffer,
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true },
        mask: {
          nextToken += 1
          return nextToken
        },
        restore: { restored.append($0) })
    }
    guard case .pending(let interruptTicket) = interruptStarted else {
      XCTFail("interrupt start \(interruptStarted)")
      return
    }
    XCTAssertEqual(
      shootdown.completionInterrupts(
        pause: pause,
        mask: {
          nextToken += 1
          return nextToken
        },
        restore: { restored.append($0) }),
      .pending(interruptTicket))
    XCTAssertEqual(
      shootdown.abandonInterrupts(
        pause: pause,
        mask: {
          nextToken += 1
          return nextToken
        },
        restore: { restored.append($0) }),
      .abandoned(ticket: interruptTicket, unacknowledged: 1))
    XCTAssertEqual(restored, [1, 2, 3, 4])
    XCTAssertEqual(nextToken, 4)
    XCTAssertEqual(pauses, 0)
  }

  /// Reference-type owner for the noncopyable coordinator so the escaping
  /// benchmark closure captures only the owner. Destruction order is exact:
  /// the coordinator dies before the CPU mailboxes and pinned target scratch.
  private final class BenchmarkRig {
    let fixture: ShootdownFixture
    let coordinator: UnsafeMutablePointer<TranslationShootdown>
    let target: UnsafeMutableBufferPointer<Int>

    init?(cpuCount: Int, targetCPU: Int) {
      fixture = ShootdownFixture(cpuCount)
      target = UnsafeMutableBufferPointer<Int>.allocate(capacity: 1)
      target.initialize(repeating: targetCPU)
      guard let value = TranslationShootdown(
        cpus: fixture.buffer, targetScratch: fixture.targetScratch)
      else {
        target.deinitialize()
        target.deallocate()
        fixture.deallocate()
        return nil
      }
      coordinator = UnsafeMutablePointer<TranslationShootdown>.allocate(capacity: 1)
      coordinator.initialize(to: value)
    }

    deinit {
      coordinator.deinitialize(count: 1)
      coordinator.deallocate()
      target.deinitialize()
      target.deallocate()
      fixture.deallocate()
    }

    func completeOne() -> Bool {
      let result = unsafe coordinator.pointee.begin(
        initiatingCpu: 0,
        targets: UnsafeBufferPointer(target),
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { cpu, _ in
          _ = self.coordinator.pointee.serveTarget(on: cpu, invalidate: { _ in true })
          return true
        })
      if case .complete = result { return true }
      return false
    }

    func abandonAndRepairOne() -> Bool {
      let first = unsafe coordinator.pointee.begin(
        initiatingCpu: 0,
        targets: UnsafeBufferPointer(target),
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { _, _ in true })
      guard case .pending = first else { return false }
      guard case .abandoned = unsafe coordinator.pointee.abandon() else { return false }
      let repair = unsafe coordinator.pointee.begin(
        initiatingCpu: 0,
        targets: UnsafeBufferPointer(target),
        broadcastAvailable: false,
        broadcastInvalidate: { _ in true },
        localInvalidate: { _ in true },
        sendIpi: { cpu, _ in
          _ = self.coordinator.pointee.serveTarget(on: cpu, invalidate: { _ in true })
          return true
        })
      if case .complete = repair { return true }
      return false
    }
  }

  /// At the 4,096-CPU scale of section 32, a shootdown with one remote target
  /// must not pay for the other CPUs on every completion poll. Each measured
  /// round starts and completes one remote invalidation, including its ticket
  /// transition, target-list capture and one acknowledgment.
  func testSparseTargetShootdownBenchmarkAtPhysicalCPUScale() {
    guard let rig = BenchmarkRig(cpuCount: 4_096, targetCPU: 2_048) else {
      XCTFail("benchmark shootdown setup")
      return
    }
    measure {
      var completions = 0
      for _ in 0..<128 {
        if rig.completeOne() { completions += 1 }
      }
      XCTAssertEqual(completions, 128)
    }
  }

  /// Abandoning a sparse shootdown has the same captured-target complexity
  /// contract as completion. Each measured round abandons one remote ticket
  /// and then completes its repair so the machine-scale rig can be reused.
  func testSparseTargetAbandonmentBenchmarkAtPhysicalCPUScale() {
    guard let rig = BenchmarkRig(cpuCount: 4_096, targetCPU: 2_048) else {
      XCTFail("benchmark shootdown setup")
      return
    }
    measure {
      var repairs = 0
      for _ in 0..<128 {
        if rig.abandonAndRepairOne() { repairs += 1 }
      }
      XCTAssertEqual(repairs, 128)
    }
  }
}
