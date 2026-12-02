import TarwinDeviceKit
import VirtioGuest
import XCTest

private final class InputFuzzRingMemory {
  struct Descriptor {
    var address: UInt64 = 0
    var length: UInt32 = 0
    var flags: UInt16 = 0
    var next: UInt16 = 0
  }

  let count = 8
  var descriptors = [Descriptor](repeating: Descriptor(), count: 8)
  var available = [UInt16](repeating: 0, count: 8)
  var availableIndex: UInt16 = 0
  var usedIDs = [UInt32](repeating: 0, count: 8)
  var usedLengths = [UInt32](repeating: 0, count: 8)
  var usedIndex: UInt16 = 0
  var heads: [UInt64: Int] = [:]
  var pendingCookie: UInt64?

  func descriptor(_ index: Int, _ address: UInt64, _ length: UInt32, _ flags: UInt16, _ next: UInt16) {
    guard descriptors.indices.contains(index) else { return }
    descriptors[index] = Descriptor(address: address, length: length, flags: flags, next: next)
  }

  func available(_ index: Int, _ head: UInt16) {
    guard available.indices.contains(index) else { return }
    available[index] = head
    if let cookie = pendingCookie { heads[cookie] = Int(head) }
  }

  func publish(_ index: UInt16) { availableIndex = index }

  func writeUsed(slot: Int, head: Int, written: UInt32) {
    guard usedIDs.indices.contains(slot) else { return }
    usedIDs[slot] = UInt32(head)
    usedLengths[slot] = written
    usedIndex &+= 1
  }
}

private enum InputFuzzPinState: Equatable {
  case live
  case completed(UInt32)
  case released
}

/// Device-response fuzzing of the virtio-input event queue owner. Input
/// bytes choose the timing and contents of used-ring completions, including
/// impossible cookies, descriptor heads and over-length write claims. The
/// oracle is ownership exactness: an unknown completion must break the
/// queue, a completed pin must retire only through drain-before-release,
/// and no pin may complete or be released twice.
final class InputDeviceResponseFuzzingTests: XCTestCase {
  private func execute(
    _ input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    guard var owner = InputQueueOwner(kind: .events, count: 8) else {
      return .violation(.invariant(100))
    }
    let memory = InputFuzzRingMemory()
    var pins: [UInt64: InputFuzzPinState] = [:]
    var lengths: [UInt64: UInt32] = [:]
    var iovas: [UInt64: UInt64] = [:]
    var nextCookie: UInt64 = 1
    var stopped = false
    var coverage = Set<UInt64>()
    var violation: DeviceKitFuzzViolation?

    func submit(_ selector: UInt8) {
      let cookie = nextCookie
      nextCookie &+= 1
      let length = UInt32(8 * (1 + Int(selector & 3)))
      let iova = 0x1000 + cookie * 0x1000
      memory.pendingCookie = cookie
      let accepted = owner.submit(
        cookie: cookie, iova: iova, bytes: length,
        descriptor: memory.descriptor, available: memory.available, publish: memory.publish)
      memory.pendingCookie = nil
      if accepted {
        if stopped || pins[cookie] != nil {
          violation = .invariant(1)
          return
        }
        pins[cookie] = .live
        lengths[cookie] = length
        iovas[cookie] = iova
        coverage.insert(1)
      } else {
        coverage.insert(stopped ? 3 : 2)
        if !stopped && !owner.broken && owner.liveBufferCount < 8 {
          // A non-full unbroken queue must admit a well-formed unique buffer.
          violation = .invariant(2)
        }
      }
    }

    func completionCandidate(_ selector: UInt8) -> UInt64? {
      let live = pins.compactMap { cookie, state in
        if case .live = state { return cookie } else { return nil }
      }.sorted()
      guard !live.isEmpty else { return nil }
      return live[Int(selector) % live.count]
    }

    func completeValid(_ selector: UInt8) {
      guard !stopped else {
        coverage.insert(14)
        return
      }
      guard let cookie = completionCandidate(selector) else {
        submit(selector)
        return
      }
      guard let head = memory.heads[cookie], let length = lengths[cookie] else {
        violation = .invariant(3)
        return
      }
      let written: UInt32
      switch selector % 4 {
      case 0: written = length
      case 1: written = min(length, 8)
      case 2: written = length &+ 1
      default: written = UInt32(selector) % (length + 1)
      }
      let slot = Int(owner.consumed) % memory.count
      memory.writeUsed(slot: slot, head: head, written: written)
      let completion = owner.poll(
        acquire: { memory.usedIndex },
        head: { memory.usedIDs[$0] },
        written: { memory.usedLengths[$0] })
      if written > length {
        coverage.insert(5)
        if !owner.broken { violation = .invariant(4) }
        return
      }
      guard let completion else {
        if !owner.broken { violation = .invariant(5) }
        return
      }
      guard completion.cookie == cookie, completion.written == written,
        case .live = pins[cookie]
      else {
        violation = .wrongClientDelivery(expected: cookie, actual: completion.cookie)
        return
      }
      pins[cookie] = .completed(written)
      coverage.insert(4)
    }

    func completeInvalid(_ selector: UInt8) {
      // A reset queue no longer consumes device completions at all; entries
      // after stop are device noise from a retired epoch, not evidence this
      // owner must process. Before stop, half the scripts use an impossible
      // descriptor index and half an in-range head that is not live. Both are
      // outside the driver's grant set and must poison the queue rather than
      // retire the wrong pin.
      guard !stopped else {
        coverage.insert(13)
        return
      }
      let liveHeads = Set(pins.compactMap { cookie, state -> Int? in
        guard case .live = state else { return nil }
        return memory.heads[cookie]
      })
      let inactive = (0..<memory.count).first { !liveHeads.contains($0) }
      let head = (selector & 1) == 0 || inactive == nil ? memory.count : inactive!
      let slot = Int(owner.consumed) % memory.count
      memory.writeUsed(slot: slot, head: head, written: 0)
      _ = owner.poll(
        acquire: { memory.usedIndex },
        head: { memory.usedIDs[$0] },
        written: { memory.usedLengths[$0] })
      coverage.insert(6)
      if !owner.broken { violation = .invariant(6) }
    }

    func completeDuplicate(_ selector: UInt8) {
      guard !stopped else {
        coverage.insert(15)
        return
      }
      let liveHeads = Set(pins.compactMap { cookie, state -> Int? in
        guard case .live = state else { return nil }
        return memory.heads[cookie]
      })
      let done = pins.compactMap { cookie, state -> UInt64? in
        // Descriptor heads are ring ownership, not permanent pin identity.
        // Once a completed descriptor has been reused for a new live buffer,
        // the device cannot emit a distinguishable stale duplicate of the old
        // head: the same bits are the live buffer's valid completion. Only a
        // completed head not currently owned by a new submission is duplicate
        // evidence the queue can and must reject.
        guard let head = memory.heads[cookie], !liveHeads.contains(head) else { return nil }
        if case .completed = state { return cookie }
        if case .released = state { return cookie }
        return nil
      }.sorted()
      guard !done.isEmpty else {
        completeValid(selector)
        return
      }
      let cookie = done[Int(selector) % done.count]
      guard let head = memory.heads[cookie], let length = lengths[cookie] else {
        violation = .invariant(7)
        return
      }
      let slot = Int(owner.consumed) % memory.count
      memory.writeUsed(slot: slot, head: head, written: min(length, 8))
      _ = owner.poll(
        acquire: { memory.usedIndex },
        head: { memory.usedIDs[$0] },
        written: { memory.usedLengths[$0] })
      coverage.insert(7)
      if !owner.broken { violation = .invariant(8) }
    }

    func releaseOne(_ selector: UInt8, drain: Bool) {
      let candidates = pins.compactMap { cookie, state -> UInt64? in
        state == .released ? nil : cookie
      }.sorted()
      guard !candidates.isEmpty else {
        coverage.insert(8)
        return
      }
      let cookie = candidates[Int(selector) % candidates.count]
      let before = pins[cookie]
      let answer = owner.release(cookie: cookie) { drain }
      if !drain {
        coverage.insert(9)
        if answer != nil || pins[cookie] != before { violation = .invariant(9) }
        return
      }
      let expected: UInt32?
      switch before {
      case .completed(let written): expected = written
      case .live: expected = stopped || owner.broken ? 0 : nil
      case .released, nil: expected = nil
      }
      guard let expected else {
        if answer != nil { violation = .invariant(10) }
        coverage.insert(10)
        return
      }
      guard answer == expected else {
        violation = .dataLost(sequence: cookie)
        return
      }
      pins[cookie] = .released
      coverage.insert(11)
    }

    for byte in input {
      guard budget.consume() else { return .incomplete }
      if let violation { return .violation(violation) }
      switch byte & 7 {
      case 0, 1:
        submit(byte >> 3)
      case 2, 3:
        completeValid(byte >> 3)
      case 4:
        completeInvalid(byte >> 3)
      case 5:
        completeDuplicate(byte >> 3)
      case 6:
        releaseOne(byte >> 3, drain: (byte & 8) != 0)
      default:
        owner.stop()
        stopped = true
        coverage.insert(12)
      }
    }
    if let violation { return .violation(violation) }

    // Terminal ownership oracle: after stop or queue breakage every unreleased
    // pin is still exactly accounted for, and draining never produces a byte
    // count for a pin that did not complete.
    if stopped || owner.broken {
      for (cookie, state) in pins where state != .released {
        guard budget.consume() else { return .incomplete }
        let answer = owner.release(cookie: cookie) { true }
        switch state {
        case .completed(let written):
          if answer != written { return .violation(.invariant(11)) }
        case .live:
          if answer != 0 { return .violation(.invariant(12)) }
        case .released:
          return .violation(.duplicatedDelivery(sequence: cookie))
        }
      }
    }
    coverage.insert(UInt64(input.count % 16) << 8)
    return .completed(coverage: Array(coverage))
  }

  func testInputQueueDeviceResponseFuzzingPreservesPinOwnership() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 0x1a11, iterations: 512,
      maximumInputBytes: 48, maximumCorpusEntries: 128, operationBudget: 128)!
    let seeds: [[UInt8]] = [
      [0, 2, 6, 7],
      [1, 3, 5, 4, 6],
      Array(0..<32),
      Array(repeating: 0xff, count: 32),
    ]
    let result = runDeviceKitFuzzCampaign(configuration: configuration, seeds: seeds) {
      input, budget in
      execute(input, budget: &budget)
    }
    if let failure = result.failure {
      XCTFail("input fuzz failure at \(failure.iteration), violation \(failure.violation), input \(failure.input)")
    }
    XCTAssertNil(result.failure)
    XCTAssertEqual(result.executions, 512)
    // The deterministic campaign must actually reach both ordinary operation
    // and protocol-violation behavior; an input generator that never mutates
    // into the malicious half is not a device-response fuzz run.
    XCTAssertGreaterThanOrEqual(result.coverageEdges, 8)
  }
}
