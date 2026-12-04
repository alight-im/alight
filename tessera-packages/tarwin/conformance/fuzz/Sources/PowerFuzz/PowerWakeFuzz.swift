import FuzzCore
import TarwinPower

/// One twelve-byte operation in a wake-lock script.
private struct PowerWakeOperation {
  var op: UInt8 = 0
  var a: UInt8 = 0
  var b: UInt8 = 0
  var c: UInt8 = 0
  var value: UInt64 = 0
}

private struct PowerWakeScript {
  let capacity: Int
  let bucketCount: Int
  let operations: [PowerWakeOperation]

  init(_ bytes: [UInt8]) {
    var input = FuzzBytes(bytes)
    let shape = input.u8()
    capacity = [1, 2, 4, 8][Int(shape % 4)]
    bucketCount = [1, 2, 3, 4, 8][Int((shape / 4) % 5)]
    let count = min(32, Int(input.u8()))
    var operations: [PowerWakeOperation] = []
    operations.reserveCapacity(count)
    for _ in 0..<count {
      var operation = PowerWakeOperation()
      operation.op = input.u8()
      operation.a = input.u8()
      operation.b = input.u8()
      operation.c = input.u8()
      operation.value = input.u64()
      operations.append(operation)
    }
    self.operations = operations
  }
}

private struct PowerModelLock {
  let holder: WakeHolder
  var state: WakeLockState
}

private func powerAppendOperation(
  _ writer: inout FuzzWriter, _ op: UInt8, _ a: UInt8, _ b: UInt8 = 0,
  _ c: UInt8 = 0, _ value: UInt64 = 0
) {
  writer.u8(op)
  writer.u8(a)
  writer.u8(b)
  writer.u8(c)
  writer.u64(value)
}

private func powerSeed(shape: UInt8, operations: [(UInt8, UInt8, UInt8, UInt8, UInt64)]) -> [UInt8] {
  var writer = FuzzWriter()
  writer.u8(shape)
  writer.u8(UInt8(operations.count))
  for operation in operations {
    powerAppendOperation(
      &writer, operation.0, operation.1, operation.2, operation.3, operation.4)
  }
  return writer.bytes
}

/// Malformed-input harness for the wake-lock objects of Tarwin section 26.2.
///
/// The input chooses a fixed table shape and then a script of acquisitions,
/// releases, revocations, expiry, object-state queries, sleep-admission tests
/// and paged holder reads. Arguments are deliberately hostile: no authority,
/// a zero process, a CPU lock without a deadline, a zero or far-future
/// deadline, overlong reasons, unknown, zero, released and fabricated lock
/// identifiers, device scopes at both ends of the word, empty pages and stale
/// page cursors. The independent oracle is the object table's public contract:
/// acquisition is capability- and deadline-validated, final close is the only
/// operation that recycles an object, expiry and revocation end the power
/// assertion but not handle lifetime, sleep is refused by exact live scopes,
/// the holder view is oldest first, and expiry notifications leave the due
/// deadline heap in deadline order.
public enum PowerWakeFuzz: FuzzTarget {
  public static let name = "power-wakelocks"
  public static let surface = "wake-lock-objects"
  public static let maximumInputBytes = 2 + 32 * 12
  public static let failureVocabulary = [
    "valid-table-refused", "malformed-buckets-accepted",
    "reason-valid-refused", "reason-too-long-accepted", "reason-copy-differs",
    "acquire-valid-refused", "acquire-invalid-accepted", "acquire-id-reused",
    "release-differs", "revoke-differs", "revoke-holder-differs",
    "expire-order-differs", "holder-differs", "state-differs",
    "page-invalid-differs", "page-cursor-differs", "page-holders-differ",
    "count-differs", "active-count-differs", "next-expiry-differs",
    "holder-list-differs", "sleep-admission-differs",
  ]

  public static func seeds() -> [[UInt8]] {
    // shape 17: capacity 2 (17 % 4 = 1), eight buckets (17 / 4 = 4, index 4).
    // A valid CPU acquisition is op 0, a = entitled | deadline-value mode.
    let validCPU: UInt8 = 1 | (2 << 4)
    // A valid display acquisition may have no deadline.
    let validDisplay: UInt8 = 1 | (1 << 2)
    let zeroDeadlineCPU: UInt8 = 1 | (1 << 4)
    return [
      [],
      powerSeed(shape: 17, operations: []),
      // Acquire one system CPU lock expiring at 11, inspect it, expire it,
      // inspect its terminal state and release the terminal object.
      powerSeed(shape: 17, operations: [
        (0, validCPU, 0, 0, 10),
        (4, 1, 0, 0, 0),
        (3, 1, 0, 0, 10),
        (5, 2, 0, 0, 0),
        (1, 0, 0, 0, 0),
      ]),
      // Revoke an active device-scoped display lock and test the same device.
      powerSeed(shape: 17, operations: [
        (0, validDisplay | 2, 0, 1, 7),
        (6, 1, 0, 0, 7),
        (2, 1, 0, 0, 0),
        (6, 1, 0, 0, 7),
        (1, 2, 0, 0, 0),
      ]),
      // Invalid acquisitions and identifiers: no entitlement, zero process,
      // CPU without a deadline, zero deadline, zero and maximum identifiers.
      powerSeed(shape: 17, operations: [
        (0, 0, 0, 0, 10),
        (0, validCPU | 0x40, 0, 0, 10),
        (0, 1, 0, 0, 0),
        (0, zeroDeadlineCPU, 0, 0, 1),
        (1, 4, 0, 0, 0),
        (2, 5, 0, 0, 0),
        (4, 6, 0, 0, 0xffff_ffff_ffff_ffff),
      ]),
      // Fill the table, overfill it, page the holders and then close both.
      powerSeed(shape: 17, operations: [
        (0, validCPU, 0, 0, 10),
        (0, validDisplay | 2, 0, 0, 7),
        (0, validCPU, 0, 0, 11),
        (7, 0, 1, 0, 0),
        (7, 1, 8, 0, 0),
        (1, 1, 0, 0, 0),
        (1, 1, 0, 0, 0),
      ]),
      // Construction must refuse a bucket table whose count is not a power
      // of two. Shape 8: capacity 1, three buckets (8 / 4 = 2, index 2).
      powerSeed(shape: 8, operations: []),
    ]
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    run(PowerWakeScript(input))
  }

  private static func reasonBytes(length: Int, seed: UInt64) -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(length)
    for index in 0..<length {
      bytes.append(UInt8(truncatingIfNeeded: seed &+ UInt64(index) &* 31 &+ 17))
    }
    return bytes
  }

  private static func makeReason(
    length: Int, seed: UInt64, result: inout FuzzEvaluation
  ) -> WakeLockReason {
    let bytes = reasonBytes(length: length, seed: seed)
    let built = WakeLockReason(bytes)
    if bytes.count > WakeLockReason.maximumBytes {
      result.require(built == nil, "reason-too-long-accepted")
      result.edge("reason:too-long")
      return WakeLockReason()
    }
    result.require(built != nil, "reason-valid-refused")
    guard let reason = built else { return WakeLockReason() }
    var copy = [UInt8](repeating: 0, count: max(1, bytes.count))
    let reported = copy.withUnsafeMutableBufferPointer { reason.copyBytes(into: $0) }
    result.require(reported == bytes.count, "reason-copy-differs")
    result.require(Array(copy.prefix(bytes.count)) == bytes, "reason-copy-differs")
    result.edge(bytes.count == WakeLockReason.maximumBytes ? "reason:maximum" : "reason:valid")
    return reason
  }

  private static func run(_ script: PowerWakeScript) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "ran")
    result.edge("capacity:\(script.capacity)")
    result.edge("buckets:\(script.bucketCount)")

    let slotAllocation = UnsafeMutableBufferPointer<WakeLockSlot>.allocate(capacity: 8)
    slotAllocation.initialize(repeating: WakeLockSlot())
    let bucketAllocation = UnsafeMutableBufferPointer<Int>.allocate(capacity: 8)
    bucketAllocation.initialize(repeating: -1)
    defer {
      slotAllocation.deinitialize()
      slotAllocation.deallocate()
      bucketAllocation.deinitialize()
      bucketAllocation.deallocate()
    }
    let slots = UnsafeMutableBufferPointer<WakeLockSlot>(
      start: slotAllocation.baseAddress, count: script.capacity)
    let buckets = UnsafeMutableBufferPointer<Int>(
      start: bucketAllocation.baseAddress, count: script.bucketCount)

    guard var locks = WakeLocks(slots: slots, deviceBuckets: buckets) else {
      if script.bucketCount == 3 {
        result.edge("init:malformed-buckets-refused")
      } else {
        result.fail("valid-table-refused")
      }
      return result
    }
    if script.bucketCount == 3 {
      result.fail("malformed-buckets-accepted")
      return result
    }
    result.edge("init:accepted")

    var objects: [UInt64: PowerModelLock] = [:]
    var acquisitionOrder: [UInt64] = []
    var releasedOrder: [UInt64] = []

    func activeIDs() -> [UInt64] {
      acquisitionOrder.filter { objects[$0]?.state == .active }
    }

    func terminalIDs() -> [UInt64] {
      acquisitionOrder.filter { objects[$0] != nil && objects[$0]?.state != .active }
    }

    func expectedHolder(_ id: UInt64) -> WakeHolder? { objects[id]?.holder }

    func chooseID(_ selector: UInt8, _ salt: UInt64) -> UInt64 {
      let active = activeIDs()
      let terminal = terminalIDs()
      switch selector % 8 {
      case 0:
        return active.first ?? terminal.first ?? salt
      case 1:
        return active.isEmpty ? salt : active[Int(salt % UInt64(active.count))]
      case 2:
        return terminal.isEmpty ? salt : terminal[Int(salt % UInt64(terminal.count))]
      case 3:
        return releasedOrder.isEmpty ? salt : releasedOrder[Int(salt % UInt64(releasedOrder.count))]
      case 4:
        return 0
      case 5:
        return UInt64.max
      case 6:
        return salt
      default:
        guard let base = active.first ?? terminal.first ?? acquisitionOrder.first else { return salt }
        return base ^ (UInt64(1) << UInt64(salt % 63))
      }
    }

    func validateTable() {
      let active = activeIDs()
      result.require(locks.count == objects.count, "count-differs")
      result.require(locks.activeCount == active.count, "active-count-differs")
      let nextExpiry = active.compactMap { objects[$0]?.holder.deadline }.min()
      result.require(locks.nextExpiry == nextExpiry, "next-expiry-differs")

      var listed: [WakeHolder] = []
      locks.forEachHolder { listed.append($0) }
      let expected = active.compactMap { objects[$0]?.holder }
      result.require(listed == expected, "holder-list-differs")

      let deviceProbes: [UInt64] = [0, 1, 7, 0xffff_ffff_ffff_ffff]
      var targets: [WakeScope] = [.system]
      targets += deviceProbes.map { WakeScope.device($0) }
      for target in targets {
        let systemHeld = active.contains { objects[$0]?.holder.scope == .system }
        let expectedPrevention: Bool
        switch target {
        case .system:
          expectedPrevention = systemHeld
        case .device(let device):
          expectedPrevention = systemHeld || active.contains {
            objects[$0]?.holder.scope == .device(device)
          }
        }
        result.require(locks.preventsSleep(target) == expectedPrevention, "sleep-admission-differs")
      }
    }

    func checkHolderAndState(_ id: UInt64) {
      let expected = expectedHolder(id)
      result.require(locks.holder(id: id) == expected, "holder-differs")
      result.require(locks.state(id: id) == objects[id]?.state, "state-differs")
    }

    func checkPage(cursor: UInt64, limit: Int) {
      let active = activeIDs()
      var start = 0
      var validCursor = true
      if cursor != 0 {
        guard let index = active.firstIndex(of: cursor) else {
          validCursor = false
          start = 0
          let actualInvalid = locks.holders(after: cursor, limit: limit) { _ in }
          result.require(actualInvalid == nil, "page-invalid-differs")
          return
        }
        start = index + 1
      }
      var expectedHolders: [WakeHolder] = []
      let end = min(active.count, start + max(0, limit))
      if start < end {
        for index in start..<end {
          if let object = objects[active[index]] { expectedHolders.append(object.holder) }
        }
      }
      let expectedNext: UInt64 = end < active.count
        ? (expectedHolders.last?.id ?? cursor) : 0
      var actualHolders: [WakeHolder] = []
      let actualNext = locks.holders(after: cursor, limit: limit) { actualHolders.append($0) }
      result.require(validCursor, "page-invalid-differs")
      result.require(actualNext == expectedNext, "page-cursor-differs")
      result.require(actualHolders == expectedHolders, "page-holders-differ")
    }

    func acquire(_ operation: PowerWakeOperation) {
      let a = operation.a
      let entitled = a & 1 != 0
      let process: UInt64 = a & 0x40 == 0 ? 1 + operation.value % 7 : 0
      let scope: WakeScope = a & 2 == 0 ? .system : .device(operation.value)
      let kind: WakeLockKind
      switch (a >> 2) % 4 {
      case 0: kind = .cpu
      case 1: kind = .display
      case 2: kind = .audio
      default: kind = .network
      }
      let deadline: UInt64?
      switch (a >> 4) % 4 {
      case 0: deadline = nil
      case 1: deadline = 0
      case 2: deadline = 1 + operation.value % 128
      default: deadline = UInt64.max - operation.value % 4
      }
      let reasonLength = [0, 1, 17, WakeLockReason.maximumBytes, WakeLockReason.maximumBytes + 1][
        Int(operation.c % 5)
      ]
      let reason = makeReason(length: reasonLength, seed: operation.value, result: &result)

      let validArguments = entitled && process != 0 && deadline != 0
        && (kind != .cpu || deadline != nil)
      let hasRoom = objects.count < script.capacity
      let expectSuccess = validArguments && hasRoom
      if !entitled { result.edge("acquire:no-entitlement") }
      if process == 0 { result.edge("acquire:zero-process") }
      if kind == .cpu && deadline == nil { result.edge("acquire:cpu-without-deadline") }
      if deadline == 0 { result.edge("acquire:zero-deadline") }
      if validArguments && !hasRoom { result.edge("acquire:table-full") }

      let id = locks.acquire(
        process, scope, entitled, kind: kind, reason: reason, deadline: deadline)
      result.require(!(expectSuccess && id == 0), "acquire-valid-refused")
      result.require(!(!expectSuccess && id != 0), "acquire-invalid-accepted")
      guard id != 0 else {
        result.edge("acquire:refused")
        return
      }
      result.require(objects[id] == nil, "acquire-id-reused")
      let holder = WakeHolder(
        process: process, id: id, scope: scope, kind: kind, reason: reason,
        deadline: deadline)
      objects[id] = PowerModelLock(holder: holder, state: .active)
      acquisitionOrder.append(id)
      result.edge("acquire:success")
      result.edge(scope == .system ? "acquire:system" : "acquire:device")
      checkHolderAndState(id)
    }

    for operation in script.operations {
      switch operation.op % 8 {
      case 0:
        acquire(operation)
      case 1:
        let id = chooseID(operation.a, operation.value)
        let expected = objects[id] != nil
        let actual = locks.release(id)
        result.require(actual == expected, "release-differs")
        if actual, let object = objects.removeValue(forKey: id) {
          releasedOrder.append(object.holder.id)
          acquisitionOrder.removeAll { $0 == id }
        }
        result.edge(actual ? "release:success" : "release:rejected")
      case 2:
        let id = chooseID(operation.a, operation.value)
        let expected = objects[id]?.state == .active ? objects[id]?.holder : nil
        let actual = locks.revoke(id)
        result.require((actual != nil) == (expected != nil), "revoke-differs")
        result.require(actual == expected, "revoke-holder-differs")
        if expected != nil { objects[id]?.state = .revoked }
        result.edge(expected != nil ? "revoke:success" : "revoke:rejected")
        if expected != nil { checkHolderAndState(id) }
      case 3:
        let now: UInt64
        switch operation.a % 5 {
        case 0: now = 0
        case 1: now = 1 + operation.value % 128
        case 2: now = UInt64.max
        case 3: now = operation.value
        default: now = operation.value == 0 ? 0 : operation.value &- 1
        }
        var expectedHolders = activeIDs().compactMap { objects[$0] }.filter {
          $0.holder.deadline.map { $0 <= now } == true
        }
        expectedHolders.sort {
          let left = $0.holder, right = $1.holder
          if left.deadline != right.deadline { return (left.deadline ?? 0) < (right.deadline ?? 0) }
          let leftSlot = WakeLocks.slot(of: left.id, limit: script.capacity) ?? 0
          let rightSlot = WakeLocks.slot(of: right.id, limit: script.capacity) ?? 0
          return leftSlot < rightSlot
        }
        var actualHolders: [WakeHolder] = []
        locks.expire(now: now) { actualHolders.append($0) }
        result.require(actualHolders == expectedHolders.map(\.holder), "expire-order-differs")
        for object in expectedHolders { objects[object.holder.id]?.state = .expired }
        result.edge(actualHolders.isEmpty ? "expire:none" : "expire:some")
        if now == UInt64.max { result.edge("expire:maximum") }
      case 4:
        let id = chooseID(operation.a, operation.value)
        result.require(locks.holder(id: id) == objects[id]?.holder, "holder-differs")
        result.edge(objects[id] == nil ? "holder:unknown" : "holder:known")
      case 5:
        let id = chooseID(operation.a, operation.value)
        result.require(locks.state(id: id) == objects[id]?.state, "state-differs")
        result.edge(objects[id] == nil ? "state:unknown" : "state:known")
      case 6:
        let target: WakeScope = operation.a & 1 == 0
          ? .system : .device(operation.value)
        let active = activeIDs()
        let systemHeld = active.contains { objects[$0]?.holder.scope == .system }
        let expected: Bool
        switch target {
        case .system:
          expected = systemHeld
        case .device(let device):
          expected = systemHeld || active.contains { objects[$0]?.holder.scope == .device(device) }
        }
        result.require(locks.preventsSleep(target) == expected, "sleep-admission-differs")
        result.edge(expected ? "sleep:prevented" : "sleep:admitted")
      default:
        let cursor = chooseID(operation.a, operation.value)
        checkPage(cursor: cursor, limit: Int(operation.b % 9))
        result.edge("page:read")
      }
      validateTable()
    }
    return result
  }
}
