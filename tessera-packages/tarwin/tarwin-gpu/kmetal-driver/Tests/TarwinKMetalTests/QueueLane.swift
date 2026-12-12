import Synchronization
import TarwinKMetal
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private struct CountingQueueHook: KMetalQueueNotificationHook {
  var count = 0
  mutating func notify() { count += 1 }
}

private func queueBytes(_ seed: UInt8, count: Int = 64) -> [UInt8] {
  (0..<count).map { seed &+ UInt8(truncatingIfNeeded: $0) }
}

private func makeRingBytes(_ byteCount: Int) -> UnsafeMutableRawBufferPointer {
  UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 64)
}

/// Behavioral tests of the serialized client/device lane composition over
/// the section 22.8 rings. The two sides share disjoint aligned ring
/// allocations, while completion ownership storage is separate fixed memory,
/// exactly the shape a trusted driver binding publishes after charging it.
private func withQueueLane(
  ownershipCapacity: Int = 8,
  _ body: (
    inout KMetalUserQueueClient<CountingQueueHook>,
    inout KMetalUserQueueDevice<CountingQueueHook>,
    UnsafeMutableRawBufferPointer, UnsafeMutableRawBufferPointer
  ) -> Void
) {
  guard let commandBytes = KMetalUserRing.byteCount(capacity: 64, slotBytes: 64),
    let completionBytesCount = KMetalUserRing.byteCount(capacity: 64, slotBytes: 64)
  else { return XCTFail("ring geometry refused") }
  let commandMemory = makeRingBytes(commandBytes)
  let completionMemory = makeRingBytes(completionBytesCount)
  let backlog = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ownershipCapacity * 64, alignment: 8)
  defer {
    commandMemory.deallocate()
    completionMemory.deallocate()
    backlog.deallocate()
  }
  guard
    let clientCommands = KMetalUserRing.initialize(
      memory: commandMemory, capacity: 64, slotBytes: 64, role: .producer),
    let deviceCommands = KMetalUserRing(
      opening: commandMemory, capacity: 64, slotBytes: 64, role: .consumer),
    let deviceCompletions = KMetalUserRing.initialize(
      memory: completionMemory, capacity: 64, slotBytes: 64, role: .producer),
    let clientCompletions = KMetalUserRing(
      opening: completionMemory, capacity: 64, slotBytes: 64, role: .consumer),
    var client = KMetalUserQueueClient(
      commands: clientCommands, completions: clientCompletions,
      doorbell: CountingQueueHook())
  else { return XCTFail("client lane setup refused") }

  let recordBuffer = UnsafeMutableBufferPointer<KMetalQueueCompletionRecord>.allocate(
    capacity: ownershipCapacity)
  for index in 0..<ownershipCapacity {
    recordBuffer.baseAddress!.advanced(by: index).initialize(to: KMetalQueueCompletionRecord())
  }
  defer {
    recordBuffer.baseAddress!.deinitialize(count: ownershipCapacity)
    recordBuffer.deallocate()
  }
  guard
    var device = KMetalUserQueueDevice(
      commands: deviceCommands, completions: deviceCompletions,
      completionRecords: recordBuffer, completionBytes: backlog,
      interrupt: CountingQueueHook())
  else { return XCTFail("device lane setup refused") }
  body(&client, &device, commandMemory, completionMemory)
}

private func submit(_ client: inout KMetalUserQueueClient<CountingQueueHook>, seed: UInt8) {
  var bytes = queueBytes(seed)
  XCTAssertEqual(bytes.withUnsafeBytes { client.submit($0) }, .accepted)
}

private func consume(
  _ device: inout KMetalUserQueueDevice<CountingQueueHook>, seed: UInt8
) -> KMetalQueueCommandToken? {
  var copy = [UInt8](repeating: 0, count: 64)
  let outcome = copy.withUnsafeMutableBytes { device.nextCommand(into: $0) }
  guard case .copied(let token) = outcome else {
    XCTFail("command was not accepted into ownership: \(outcome)")
    return nil
  }
  XCTAssertEqual(copy, queueBytes(seed))
  return token
}

private func completionBytes(_ seed: UInt8) -> [UInt8] { queueBytes(seed &+ 0x80) }

private func complete(
  _ device: inout KMetalUserQueueDevice<CountingQueueHook>,
  _ token: KMetalQueueCommandToken, seed: UInt8
) -> KMetalQueueCompletion {
  var bytes = completionBytes(seed)
  return bytes.withUnsafeBytes { device.complete(token, bytes: $0) }
}

private func seizeUnconsumed(
  _ device: inout KMetalUserQueueDevice<CountingQueueHook>, seed: UInt8
) -> KMetalQueueCommandToken? {
  var copy = [UInt8](repeating: 0, count: 64)
  let outcome = copy.withUnsafeMutableBytes { device.takeUnconsumedCommandForDrain(into: $0) }
  guard case .transferred(let token) = outcome else {
    XCTFail("unconsumed command \(seed) did not transfer: \(outcome)")
    return nil
  }
  XCTAssertEqual(copy, queueBytes(seed))
  return token
}

final class KMetalUserQueueLaneTests: XCTestCase {

  func testCompletionOwnershipStorageMustBeDisjoint() {
    guard let commandBytes = KMetalUserRing.byteCount(capacity: 64, slotBytes: 64),
      let completionBytesCount = KMetalUserRing.byteCount(capacity: 64, slotBytes: 64)
    else { return XCTFail("ring geometry refused") }
    let commandMemory = makeRingBytes(commandBytes)
    let completionMemory = makeRingBytes(completionBytesCount)
    defer {
      commandMemory.deallocate()
      completionMemory.deallocate()
    }
    guard
      let deviceCommands = KMetalUserRing.initialize(
        memory: commandMemory, capacity: 64, slotBytes: 64, role: .consumer),
      let deviceCompletions = KMetalUserRing.initialize(
        memory: completionMemory, capacity: 64, slotBytes: 64, role: .producer)
    else { return XCTFail("ring setup refused") }
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 16)
    defer { storage.deallocate() }
    let recordPointer = storage.baseAddress!.assumingMemoryBound(
      to: KMetalQueueCompletionRecord.self)
    recordPointer.initialize(to: KMetalQueueCompletionRecord())
    defer { recordPointer.deinitialize(count: 1) }
    let records = UnsafeMutableBufferPointer(start: recordPointer, count: 1)
    let overlappingBacklog = UnsafeMutableRawBufferPointer(
      start: storage.baseAddress, count: 64)
    if case .some = KMetalUserQueueDevice(
      commands: deviceCommands, completions: deviceCompletions,
      completionRecords: records, completionBytes: overlappingBacklog,
      interrupt: CountingQueueHook())
    { XCTFail("overlapping completion ownership storage admitted") }
  }

  func testCommandAndCompletionCrossByteExactWithPostPublicationNotifications() {
    withQueueLane { client, device, _, _ in
      submit(&client, seed: 3)
      XCTAssertEqual(client.withDoorbell { $0.count }, 1)
      guard let token = consume(&device, seed: 3) else { return }
      XCTAssertEqual(complete(&device, token, seed: 3), .published)
      XCTAssertEqual(device.withInterrupt { $0.count }, 1)
      var receipt = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        receipt.withUnsafeMutableBytes { client.pollCompletion(into: $0) }, .copied)
      XCTAssertEqual(receipt, completionBytes(3))
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testCommandRingFullIsNonSubmissionAndRaisesNoDoorbell() {
    withQueueLane { client, _, _, _ in
      var written = 0
      while written < 64 {
        submit(&client, seed: UInt8(truncatingIfNeeded: written + 1))
        written += 1
      }
      var extra = queueBytes(99)
      XCTAssertEqual(extra.withUnsafeBytes { client.submit($0) }, .full)
      XCTAssertEqual(client.withDoorbell { $0.count }, 64)
    }
  }

  func testCompletionRingFullRetainsExactEvidenceAndPublishesItFIFO() {
    withQueueLane(ownershipCapacity: 65) { client, device, _, _ in
      var tokens: [KMetalQueueCommandToken] = []
      for index in 0..<64 {
        submit(&client, seed: UInt8(truncatingIfNeeded: index + 1))
        guard let token = consume(
          &device, seed: UInt8(truncatingIfNeeded: index + 1))
        else { return }
        tokens.append(token)
      }
      // The command ring's consumer position advanced, so one newer command
      // can be published before any completion leaves the completion ring.
      submit(&client, seed: 65)
      guard let retainedToken = consume(&device, seed: 65) else { return }
      tokens.append(retainedToken)

      // Complete out of command order. FIFO means the order completion
      // evidence is offered, not the order the commands happened to arrive.
      for index in stride(from: 63, through: 1, by: -2) {
        XCTAssertEqual(
          complete(&device, tokens[index], seed: UInt8(truncatingIfNeeded: index + 1)),
          .published)
      }
      for index in stride(from: 62, through: 0, by: -2) {
        XCTAssertEqual(
          complete(&device, tokens[index], seed: UInt8(truncatingIfNeeded: index + 1)),
          .published)
      }
      XCTAssertEqual(device.withInterrupt { $0.count }, 64)
      XCTAssertEqual(complete(&device, retainedToken, seed: 65), .retained)
      XCTAssertEqual(device.withInterrupt { $0.count }, 64)
      XCTAssertEqual(device.retainedCompletions, 1)

      let offeredSeeds = stride(from: 63, through: 1, by: -2).map { UInt8($0 + 1) }
        + stride(from: 62, through: 0, by: -2).map { UInt8($0 + 1) }
      var receipt = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        receipt.withUnsafeMutableBytes { client.pollCompletion(into: $0) }, .copied)
      XCTAssertEqual(receipt, completionBytes(offeredSeeds[0]))
      XCTAssertEqual(device.serviceCompletions(), .published(1))
      XCTAssertEqual(device.withInterrupt { $0.count }, 65)

      // Drain every completion and check the exact publication order: the
      // completion evidence order already in the ring, with the retained
      // newer receipt after all of it.
      for seed in offeredSeeds.dropFirst() + [65] {
        receipt = [UInt8](repeating: 0, count: 64)
        XCTAssertEqual(
          receipt.withUnsafeMutableBytes { client.pollCompletion(into: $0) }, .copied)
        XCTAssertEqual(receipt, completionBytes(seed))
      }
      XCTAssertEqual(
        receipt.withUnsafeMutableBytes { client.pollCompletion(into: $0) }, .empty)
    }
  }

  func testDuplicateAndStaleCompletionTokensOwnNothing() {
    withQueueLane { client, device, _, _ in
      submit(&client, seed: 8)
      guard let token = consume(&device, seed: 8) else { return }
      XCTAssertEqual(complete(&device, token, seed: 8), .published)
      XCTAssertEqual(complete(&device, token, seed: 8), .unowned)
      var receipt = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        receipt.withUnsafeMutableBytes { client.pollCompletion(into: $0) }, .copied)
      XCTAssertEqual(
        receipt.withUnsafeMutableBytes { client.pollCompletion(into: $0) }, .empty)
      XCTAssertEqual(complete(&device, token, seed: 8), .unowned)
    }
  }

  func testCompletionOwnershipCapacityLeavesCommandRingedAsBackpressure() {
    withQueueLane(ownershipCapacity: 4) { client, device, _, _ in
      var tokens: [KMetalQueueCommandToken] = []
      for index in 0..<5 { submit(&client, seed: UInt8(index + 1)) }
      for index in 0..<4 {
        guard let token = consume(&device, seed: UInt8(index + 1)) else { return }
        tokens.append(token)
      }
      var scratch = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        scratch.withUnsafeMutableBytes { device.nextCommand(into: $0) },
        .completionCapacity)
      XCTAssertEqual(complete(&device, tokens[0], seed: 1), .published)
      guard let fifth = consume(&device, seed: 5) else { return }
      XCTAssertEqual(complete(&device, fifth, seed: 5), .published)
    }
  }

  func testCommandScratchOverlappingTransportIsMalformedAndConsumesNothing() {
    withQueueLane { client, device, _, completionMemory in
      submit(&client, seed: 11)
      let overlapping = UnsafeMutableRawBufferPointer(
        start: completionMemory.baseAddress, count: 64)
      XCTAssertEqual(device.nextCommand(into: overlapping), .malformed)
      guard consume(&device, seed: 11) != nil else { return }
    }
  }

  func testMalformedCompletionInputDoesNotConsumeOwnership() {
    withQueueLane { client, device, _, _ in
      submit(&client, seed: 12)
      guard let token = consume(&device, seed: 12) else { return }
      var short = [UInt8](repeating: 1, count: 63)
      XCTAssertEqual(
        short.withUnsafeBytes { device.complete(token, bytes: $0) }, .malformed)
      XCTAssertEqual(device.activeCommands, 1)
      XCTAssertEqual(complete(&device, token, seed: 12), .published)
    }
  }

  func testCommandRingCorruptionQuarantinesBothHalvesWithoutNotifications() {
    withQueueLane { client, device, commandMemory, _ in
      submit(&client, seed: 20)
      let before = client.withDoorbell { $0.count }
      let head = commandMemory.baseAddress!.assumingMemoryBound(to: Atomic<UInt64>.self)
      head.pointee.store(65, ordering: .releasing)
      var scratch = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        scratch.withUnsafeMutableBytes { device.nextCommand(into: $0) }, .violation)
      XCTAssertEqual(device.state, .quarantined)
      var command = queueBytes(21)
      XCTAssertEqual(command.withUnsafeBytes { client.submit($0) }, .violation)
      XCTAssertEqual(client.state, .quarantined)
      XCTAssertEqual(client.withDoorbell { $0.count }, before)
      XCTAssertEqual(command.withUnsafeBytes { client.submit($0) }, .quarantined)
    }
  }

  func testCompletionRingCorruptionQuarantinesWithoutClientVisibility() {
    withQueueLane { client, device, _, completionMemory in
      submit(&client, seed: 30)
      guard let token = consume(&device, seed: 30) else { return }
      let head = completionMemory.baseAddress!.assumingMemoryBound(to: Atomic<UInt64>.self)
      head.pointee.store(65, ordering: .releasing)
      XCTAssertEqual(complete(&device, token, seed: 30), .quarantined)
      XCTAssertEqual(device.state, .quarantined)
      client.quarantine()
      var receipt = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        receipt.withUnsafeMutableBytes { client.pollCompletion(into: $0) }, .quarantined)
    }
  }

  func testRetirementStopsSubmissionButNotCompletionDrain() {
    withQueueLane { client, device, _, _ in
      submit(&client, seed: 40)
      client.retire()
      var command = queueBytes(41)
      XCTAssertEqual(command.withUnsafeBytes { client.submit($0) }, .retired)
      guard let token = consume(&device, seed: 40) else { return }
      XCTAssertEqual(complete(&device, token, seed: 40), .published)
      var receipt = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        receipt.withUnsafeMutableBytes { client.pollCompletion(into: $0) }, .copied)
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testReorderedCompletionsPublishInEvidenceOrder() {
    withQueueLane { client, device, _, _ in
      submit(&client, seed: 50)
      submit(&client, seed: 51)
      submit(&client, seed: 52)
      guard let first = consume(&device, seed: 50), let second = consume(&device, seed: 51),
        let third = consume(&device, seed: 52)
      else { return }
      XCTAssertEqual(complete(&device, third, seed: 52), .published)
      XCTAssertEqual(complete(&device, first, seed: 50), .published)
      XCTAssertEqual(complete(&device, second, seed: 51), .published)
      for seed in [UInt8(52), 50, 51] {
        var receipt = [UInt8](repeating: 0, count: 64)
        XCTAssertEqual(
          receipt.withUnsafeMutableBytes { client.pollCompletion(into: $0) }, .copied)
        XCTAssertEqual(receipt, completionBytes(seed))
      }
    }
  }

  func testActiveCommandsDrainInConsumptionOrderExactlyOnceAcrossQuarantine() {
    withQueueLane(ownershipCapacity: 4) { client, device, commandMemory, _ in
      submit(&client, seed: 60)
      submit(&client, seed: 61)
      submit(&client, seed: 62)
      guard let first = consume(&device, seed: 60), let second = consume(&device, seed: 61),
        let third = consume(&device, seed: 62)
      else { return }

      // Corrupt the shared positions after consumption. Private accepted-work
      // ownership remains exact even though the rings can never be trusted again.
      let head = commandMemory.baseAddress!.assumingMemoryBound(to: Atomic<UInt64>.self)
      head.pointee.store(65, ordering: .releasing)
      device.quarantine()
      XCTAssertEqual(device.activeCommands, 3)
      XCTAssertFalse(device.transportDrained())

      guard case .transferred(let drainedFirst) = device.takeActiveCommandForDrain()
      else { return XCTFail("the first accepted command did not drain first") }
      XCTAssertEqual(drainedFirst, first)
      XCTAssertEqual(device.activeCommands, 2)
      XCTAssertEqual(device.drainingLeases, 1)
      XCTAssertFalse(device.transportDrained())
      XCTAssertFalse(device.finishDrain(second), "a still-active token finished a drain lease")
      XCTAssertTrue(device.finishDrain(first))
      XCTAssertFalse(device.finishDrain(first), "a drain lease finished twice")

      guard case .transferred(let drainedSecond) = device.takeActiveCommandForDrain(),
        case .transferred(let drainedThird) = device.takeActiveCommandForDrain()
      else { return XCTFail("later accepted commands did not drain in order") }
      XCTAssertEqual(drainedSecond, second)
      XCTAssertEqual(drainedThird, third)
      XCTAssertEqual(device.takeActiveCommandForDrain(), .empty)
      XCTAssertTrue(device.finishDrain(second))
      XCTAssertTrue(device.finishDrain(third))
      XCTAssertEqual(device.drainingLeases, 0)
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testRetainedCompletionDrainCopiesExactBytesWithoutRingPublication() {
    withQueueLane(ownershipCapacity: 65) { client, device, _, _ in
      var tokens: [KMetalQueueCommandToken] = []
      for index in 0..<65 {
        submit(&client, seed: UInt8(index + 1))
        guard let token = consume(&device, seed: UInt8(index + 1)) else { return }
        tokens.append(token)
      }
      for index in 0..<64 {
        XCTAssertEqual(
          complete(&device, tokens[index], seed: UInt8(index + 1)), .published)
      }
      XCTAssertEqual(complete(&device, tokens[64], seed: 65), .retained)
      XCTAssertEqual(device.retainedCompletions, 1)
      let interrupts = device.withInterrupt { $0.count }
      device.quarantine()
      XCTAssertFalse(device.transportDrained())

      var drainedBytes = [UInt8](repeating: 0, count: 64)
      let transfer = drainedBytes.withUnsafeMutableBytes {
        device.takeRetainedCompletionForDrain(into: $0)
      }
      guard case .transferred(let drainedToken) = transfer
      else { return XCTFail("the retained completion did not transfer") }
      XCTAssertEqual(drainedToken, tokens[64])
      XCTAssertEqual(drainedBytes, completionBytes(65))
      XCTAssertEqual(device.retainedCompletions, 0)
      XCTAssertEqual(device.drainingLeases, 1)
      XCTAssertEqual(device.withInterrupt { $0.count }, interrupts)
      XCTAssertFalse(device.transportDrained())
      XCTAssertTrue(device.finishDrain(drainedToken))
      XCTAssertTrue(device.transportDrained())
      drainedBytes = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        drainedBytes.withUnsafeMutableBytes {
          device.takeRetainedCompletionForDrain(into: $0)
        }, .empty)
    }
  }

  func testOutOfOrderCompletionAndDrainMatchAReferenceOwnershipModel() {
    withQueueLane(ownershipCapacity: 32) { client, device, _, _ in
      var active: [KMetalQueueCommandToken] = []
      var leases: [KMetalQueueCommandToken] = []
      var completed: [KMetalQueueCommandToken] = []
      for index in 0..<32 {
        submit(&client, seed: UInt8(index + 1))
        guard let token = consume(&device, seed: UInt8(index + 1)) else { return }
        active.append(token)
      }
      device.retire()

      var random: UInt64 = 0x9e37_79b9_7f4a_7c15
      func nextRandom() -> UInt64 {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return random >> 32
      }

      for step in 0..<160 {
        switch nextRandom() % 4 {
        case 0 where !active.isEmpty:
          let position = Int(nextRandom() % UInt64(active.count))
          let token = active.remove(at: position)
          XCTAssertEqual(
            complete(&device, token, seed: UInt8(truncatingIfNeeded: step)),
            .published, "reference-active token \(step) did not complete")
          completed.append(token)
        case 1 where !active.isEmpty:
          let expected = active.removeFirst()
          guard case .transferred(let token) = device.takeActiveCommandForDrain()
          else { return XCTFail("reference-active ownership missing at step \(step)") }
          XCTAssertEqual(token, expected)
          leases.append(token)
        case 2 where !leases.isEmpty:
          let position = Int(nextRandom() % UInt64(leases.count))
          XCTAssertTrue(device.finishDrain(leases.remove(at: position)))
        default:
          if let stale = completed.last { XCTAssertFalse(device.finishDrain(stale)) }
        }
        XCTAssertEqual(device.activeCommands, active.count)
        XCTAssertEqual(device.drainingLeases, leases.count)
      }

      while !active.isEmpty {
        let expected = active.removeFirst()
        guard case .transferred(let token) = device.takeActiveCommandForDrain()
        else { return XCTFail("final reference-active ownership did not drain") }
        XCTAssertEqual(token, expected)
        leases.append(token)
      }
      for lease in leases { XCTAssertTrue(device.finishDrain(lease)) }
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testDrainTransferRetiresOrdinaryCompletionAuthority() {
    withQueueLane { client, device, _, _ in
      submit(&client, seed: 80)
      guard let token = consume(&device, seed: 80) else { return }
      device.retire()
      guard case .transferred(let drained) = device.takeActiveCommandForDrain()
      else { return XCTFail("retired active ownership did not transfer") }
      XCTAssertEqual(drained, token)
      XCTAssertEqual(complete(&device, token, seed: 80), .unowned)
      XCTAssertEqual(device.activeCommands, 0)
      XCTAssertTrue(device.finishDrain(token))
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testLiveDrainIsRefusedAndNormalCompletionStaysTheOnlyOwnershipTransition() {
    withQueueLane { client, device, _, _ in
      submit(&client, seed: 70)
      guard let token = consume(&device, seed: 70) else { return }
      XCTAssertEqual(device.takeActiveCommandForDrain(), .live)
      var retained = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        retained.withUnsafeMutableBytes { device.takeRetainedCompletionForDrain(into: $0) },
        .live)
      XCTAssertEqual(complete(&device, token, seed: 70), .published)
      device.retire()
      XCTAssertEqual(device.takeActiveCommandForDrain(), .empty)
      var short = [UInt8](repeating: 0, count: 63)
      XCTAssertEqual(
        short.withUnsafeMutableBytes { device.takeRetainedCompletionForDrain(into: $0) },
        .malformed)
      XCTAssertFalse(device.finishDrain(token), "a normally completed token became a drain lease")
      var receipt = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        receipt.withUnsafeMutableBytes { client.pollCompletion(into: $0) }, .copied)
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testRetirementSeizesUnconsumedCommandsInPublicationOrderExactlyOnce() {
    withQueueLane { client, device, _, _ in
      submit(&client, seed: 90)
      submit(&client, seed: 91)
      submit(&client, seed: 92)
      device.retire()
      XCTAssertFalse(device.transportDrained())

      var seized: [KMetalQueueCommandToken] = []
      for seed in [UInt8(90), 91, 92] {
        guard let token = seizeUnconsumed(&device, seed: seed) else { return }
        XCTAssertEqual(device.activeCommands, 0)
        XCTAssertEqual(device.drainingLeases, seized.count + 1)
        XCTAssertEqual(
          complete(&device, token, seed: seed), .unowned,
          "a seized drain lease retained ordinary completion authority")
        seized.append(token)
      }
      var scratch = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        scratch.withUnsafeMutableBytes { device.takeUnconsumedCommandForDrain(into: $0) },
        .empty)
      XCTAssertFalse(device.transportDrained())

      XCTAssertTrue(device.finishDrain(seized[2]))
      XCTAssertTrue(device.finishDrain(seized[0]))
      XCTAssertTrue(device.finishDrain(seized[1]))
      XCTAssertFalse(device.finishDrain(seized[1]), "a seized drain lease finished twice")
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testUnconsumedSeizureWaitsBehindAlreadyConsumedOwnership() {
    withQueueLane { client, device, _, _ in
      submit(&client, seed: 100)
      guard let consumed = consume(&device, seed: 100) else { return }
      submit(&client, seed: 101)
      device.retire()

      var copy = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        copy.withUnsafeMutableBytes { device.takeUnconsumedCommandForDrain(into: $0) },
        .orderedOwnershipOutstanding)
      XCTAssertEqual(copy, [UInt8](repeating: 0, count: 64))

      guard case .transferred(let drained) = device.takeActiveCommandForDrain()
      else { return XCTFail("the older active command did not transfer") }
      XCTAssertEqual(drained, consumed)
      XCTAssertTrue(device.finishDrain(consumed))
      guard let seized = seizeUnconsumed(&device, seed: 101) else { return }
      XCTAssertTrue(device.finishDrain(seized))
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testUnconsumedSeizureWaitsBehindRetainedCompletionEvidence() {
    withQueueLane(ownershipCapacity: 65) { client, device, _, _ in
      var tokens: [KMetalQueueCommandToken] = []
      for index in 0..<65 {
        submit(&client, seed: UInt8(index + 1))
        guard let token = consume(&device, seed: UInt8(index + 1)) else { return }
        tokens.append(token)
      }
      for index in 0..<64 {
        XCTAssertEqual(
          complete(&device, tokens[index], seed: UInt8(index + 1)), .published)
      }
      XCTAssertEqual(complete(&device, tokens[64], seed: 65), .retained)
      submit(&client, seed: 66)
      device.retire()

      var copy = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        copy.withUnsafeMutableBytes { device.takeUnconsumedCommandForDrain(into: $0) },
        .orderedOwnershipOutstanding)

      var retained = [UInt8](repeating: 0, count: 64)
      guard case .transferred(let retainedToken) = retained.withUnsafeMutableBytes({
        device.takeRetainedCompletionForDrain(into: $0)
      }) else { return XCTFail("the older retained completion did not transfer") }
      XCTAssertEqual(retainedToken, tokens[64])
      XCTAssertTrue(device.finishDrain(retainedToken))
      guard let seized = seizeUnconsumed(&device, seed: 66) else { return }
      XCTAssertTrue(device.finishDrain(seized))
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testCompletionCapacityLeavesUnconsumedCommandRingedUntilALeaseFinishes() {
    withQueueLane(ownershipCapacity: 4) { client, device, _, _ in
      for index in 0..<5 { submit(&client, seed: UInt8(index + 1)) }
      var tokens: [KMetalQueueCommandToken] = []
      for index in 0..<4 {
        guard let token = consume(&device, seed: UInt8(index + 1)) else { return }
        tokens.append(token)
      }
      device.retire()
      for _ in 0..<4 {
        XCTAssertNotEqual(device.takeActiveCommandForDrain(), .empty)
      }
      XCTAssertEqual(device.drainingLeases, 4)

      var copy = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        copy.withUnsafeMutableBytes { device.takeUnconsumedCommandForDrain(into: $0) },
        .completionCapacity)
      XCTAssertTrue(device.finishDrain(tokens[0]))
      guard let seized = seizeUnconsumed(&device, seed: 5) else { return }
      for token in tokens.dropFirst() { XCTAssertTrue(device.finishDrain(token)) }
      XCTAssertTrue(device.finishDrain(seized))
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testTransportIntactQuarantineSeizesValidUnconsumedCommands() {
    withQueueLane { client, device, _, _ in
      submit(&client, seed: 110)
      submit(&client, seed: 111)
      device.quarantinePreservingCommandRingEvidence()
      XCTAssertEqual(device.state, .quarantined)
      XCTAssertTrue(device.commandRingEvidenceIntact)
      XCTAssertFalse(device.transportDrained())

      guard let first = seizeUnconsumed(&device, seed: 110),
        let second = seizeUnconsumed(&device, seed: 111)
      else { return }
      var scratch = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        scratch.withUnsafeMutableBytes { device.takeUnconsumedCommandForDrain(into: $0) },
        .empty)
      XCTAssertTrue(device.finishDrain(first))
      XCTAssertTrue(device.finishDrain(second))
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testConservativeQuarantineCannotInventOwnershipFromRingBytes() {
    withQueueLane { client, device, _, _ in
      submit(&client, seed: 120)
      device.quarantine()
      XCTAssertFalse(device.commandRingEvidenceIntact)
      var copy = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        copy.withUnsafeMutableBytes { device.takeUnconsumedCommandForDrain(into: $0) },
        .transportLost)
      XCTAssertEqual(copy, [UInt8](repeating: 0, count: 64))
      // Because this quarantine form does not assert that the shared positions
      // remained evidence, the exact provable remainder is empty private
      // ownership. Recovery must use the wider context/client teardown path for
      // anything the bytes might have meant.
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testCorruptionObservedDuringSeizureLatchesTransportLoss() {
    withQueueLane { client, device, commandMemory, _ in
      submit(&client, seed: 130)
      device.quarantinePreservingCommandRingEvidence()
      let head = commandMemory.baseAddress!.assumingMemoryBound(to: Atomic<UInt64>.self)
      head.pointee.store(65, ordering: .releasing)
      var copy = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        copy.withUnsafeMutableBytes { device.takeUnconsumedCommandForDrain(into: $0) },
        .violation)
      XCTAssertFalse(device.commandRingEvidenceIntact)
      XCTAssertEqual(
        copy.withUnsafeMutableBytes { device.takeUnconsumedCommandForDrain(into: $0) },
        .transportLost)
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testLiveAndMalformedSeizureConsumeNothing() {
    withQueueLane { client, device, commandMemory, _ in
      submit(&client, seed: 140)
      var copy = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        copy.withUnsafeMutableBytes { device.takeUnconsumedCommandForDrain(into: $0) },
        .live)
      device.retire()
      var short = [UInt8](repeating: 0, count: 63)
      XCTAssertEqual(
        short.withUnsafeMutableBytes { device.takeUnconsumedCommandForDrain(into: $0) },
        .malformed)
      let overlapping = UnsafeMutableRawBufferPointer(
        start: commandMemory.baseAddress, count: 64)
      XCTAssertEqual(
        device.takeUnconsumedCommandForDrain(into: overlapping), .malformed)
      guard let seized = seizeUnconsumed(&device, seed: 140) else { return }
      XCTAssertTrue(device.finishDrain(seized))
      XCTAssertTrue(device.transportDrained())
    }
  }

  func testDrainValidationCorruptionQuarantinesARetiringLane() {
    withQueueLane { client, device, commandMemory, _ in
      submit(&client, seed: 150)
      device.retire()
      let head = commandMemory.baseAddress!.assumingMemoryBound(to: Atomic<UInt64>.self)
      head.pointee.store(65, ordering: .releasing)
      XCTAssertFalse(device.transportDrained())
      XCTAssertEqual(device.state, .quarantined)
      XCTAssertFalse(device.commandRingEvidenceIntact)
      var copy = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        copy.withUnsafeMutableBytes { device.takeUnconsumedCommandForDrain(into: $0) },
        .transportLost)
      XCTAssertTrue(device.transportDrained())
    }
  }
}

final class KMetalUserQueueLaneScaleBenchmarkTests: XCTestCase {
  private func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testLaneLifecycleCostDoesNotGrowWithHistory() {
    withQueueLane(ownershipCapacity: 16) { client, device, _, _ in
      var times: [UInt64] = []
      var failures = 0
      var start = nanoseconds()
      let iterations = 20_000
      let batch = 2_000
      for iteration in 0..<iterations {
        var command = queueBytes(UInt8(truncatingIfNeeded: iteration))
        guard command.withUnsafeBytes({ client.submit($0) }) == .accepted else {
          failures += 1
          continue
        }
        var scratch = [UInt8](repeating: 0, count: 64)
        guard case .copied(let token) = scratch.withUnsafeMutableBytes({
          device.nextCommand(into: $0)
        }) else {
          failures += 1
          continue
        }
        var receipt = queueBytes(UInt8(truncatingIfNeeded: iteration &+ 1))
        guard receipt.withUnsafeBytes({ device.complete(token, bytes: $0) }) == .published else {
          failures += 1
          continue
        }
        var copy = [UInt8](repeating: 0, count: 64)
        guard copy.withUnsafeMutableBytes({ client.pollCompletion(into: $0) }) == .copied else {
          failures += 1
          continue
        }
        if (iteration + 1) % batch == 0 {
          let end = nanoseconds()
          times.append(end - start)
          start = end
        }
      }
      XCTAssertEqual(failures, 0)
      let half = times.count / 2
      guard let first = times[1..<half].min(), let second = times[half...].min() else {
        return XCTFail("missing benchmark batches")
      }
      print("kmetal user queue lifecycle: \(Double(second) / Double(batch)) ns; batches \(times)")
      XCTAssertLessThanOrEqual(second, first * 3)
    }
  }

  /// Cost of repeated accept/transfer/finish drain cycles at one fixed
  /// ownership capacity. The active list makes the operation independent of
  /// how much completion storage the lane provisioned.
  private func drainCycleCost(ownershipCapacity: Int, iterations: Int) -> UInt64? {
    guard let commandBytes = KMetalUserRing.byteCount(capacity: 64, slotBytes: 64),
      let completionBytesCount = KMetalUserRing.byteCount(capacity: 64, slotBytes: 64)
    else { return nil }
    let commandMemory = makeRingBytes(commandBytes)
    let completionMemory = makeRingBytes(completionBytesCount)
    let backlog = UnsafeMutableRawBufferPointer.allocate(
      byteCount: ownershipCapacity * 64, alignment: 8)
    let recordBuffer = UnsafeMutableBufferPointer<KMetalQueueCompletionRecord>.allocate(
      capacity: ownershipCapacity)
    for index in 0..<ownershipCapacity {
      recordBuffer.baseAddress!.advanced(by: index).initialize(to: KMetalQueueCompletionRecord())
    }
    defer {
      commandMemory.deallocate()
      completionMemory.deallocate()
      backlog.deallocate()
      recordBuffer.baseAddress!.deinitialize(count: ownershipCapacity)
      recordBuffer.deallocate()
    }
    guard
      let clientCommands = KMetalUserRing.initialize(
        memory: commandMemory, capacity: 64, slotBytes: 64, role: .producer),
      let deviceCommands = KMetalUserRing(
        opening: commandMemory, capacity: 64, slotBytes: 64, role: .consumer),
      let deviceCompletions = KMetalUserRing.initialize(
        memory: completionMemory, capacity: 64, slotBytes: 64, role: .producer),
      let clientCompletions = KMetalUserRing(
        opening: completionMemory, capacity: 64, slotBytes: 64, role: .consumer),
      var client = KMetalUserQueueClient(
        commands: clientCommands, completions: clientCompletions,
        doorbell: CountingQueueHook()),
      var device = KMetalUserQueueDevice(
        commands: deviceCommands, completions: deviceCompletions,
        completionRecords: recordBuffer, completionBytes: backlog,
        interrupt: CountingQueueHook())
    else { return nil }
    device.retire()

    var best = UInt64.max
    for _ in 0..<8 {
      let start = nanoseconds()
      for iteration in 0..<iterations {
        let command = queueBytes(UInt8(truncatingIfNeeded: iteration))
        guard command.withUnsafeBytes({ client.submit($0) }) == .accepted else { return nil }
        var scratch = [UInt8](repeating: 0, count: 64)
        guard case .copied(let token) = scratch.withUnsafeMutableBytes({
          device.nextCommand(into: $0)
        }) else { return nil }
        guard case .transferred(let drained) = device.takeActiveCommandForDrain(),
          drained == token, device.finishDrain(token)
        else { return nil }
      }
      best = min(best, nanoseconds() - start)
    }
    return best
  }

  func testDrainLeaseCostDoesNotGrowWithOwnershipCapacity() {
    let iterations = 4_000
    guard let few = drainCycleCost(ownershipCapacity: 64, iterations: iterations),
      let many = drainCycleCost(ownershipCapacity: 2_048, iterations: iterations)
    else { return XCTFail("drain benchmark setup refused") }
    print(
      "kmetal user queue drain: \(Double(few) / Double(iterations)) ns with 64 records, "
        + "\(Double(many) / Double(iterations)) with 2,048")
    XCTAssertLessThanOrEqual(many, few * 3, "drain cost grew from \(few) to \(many) ns")
  }
}
