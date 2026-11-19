import XCTest
@testable import TarwinSync

private final class ShootdownFixture {
  let count: Int
  let states: UnsafeMutablePointer<TranslationShootdownCpuState>
  let references: UnsafeMutableBufferPointer<TranslationShootdownCpuReference>

  init(_ count: Int) {
    self.count = count
    states = UnsafeMutablePointer<TranslationShootdownCpuState>.allocate(capacity: count)
    references = UnsafeMutableBufferPointer<TranslationShootdownCpuReference>.allocate(capacity: count)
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

  func deallocate() {
    for i in 0..<count {
      references.baseAddress!.advanced(by: i).deinitialize(count: 1)
      states.advanced(by: i).deinitialize(count: 1)
    }
    references.deallocate()
    states.deallocate()
  }
}

final class TranslationShootdownTests: XCTestCase {
  func testBroadcastInvalidatesWithoutPerCpuIPIs() {
    let fixture = ShootdownFixture(4)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(cpus: fixture.buffer) else {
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
    XCTAssertEqual(shootdown.completion(), .idle)
  }

  func testOnlyInitiatingCpuUsesLocalInvalidationEvenWhenBroadcastExists() {
    let fixture = ShootdownFixture(2)
    defer { fixture.deallocate() }
    guard let shootdown = TranslationShootdown(cpus: fixture.buffer) else {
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
    if TranslationShootdown(cpus: UnsafeBufferPointer(duplicate)) != nil { duplicateAccepted = true }
    XCTAssertFalse(duplicateAccepted)
    guard let shootdown = TranslationShootdown(cpus: fixture.buffer) else {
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
    guard let shootdown = TranslationShootdown(cpus: fixture.buffer) else {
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
    guard let shootdown = TranslationShootdown(cpus: fixture.buffer) else {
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
}
