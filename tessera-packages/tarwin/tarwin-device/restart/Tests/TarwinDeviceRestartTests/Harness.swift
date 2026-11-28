import TarwinDevice
import TarwinDeviceKit
import TarwinDeviceRestart

final class RestartStateTestBacking: RestartStateBacking {
  var bytes: [UInt8]
  var failWrites = false
  var truncateNextCommit = false
  var dropNextCommit = false
  private(set) var flushCount = 0

  init(byteCount: Int = 4096) {
    bytes = Array(repeating: 0, count: byteCount)
  }

  var byteCount: Int { bytes.count }

  func read(offset: Int, count: Int) -> [UInt8]? {
    guard offset >= 0, count >= 0, offset <= bytes.count, count <= bytes.count - offset else {
      return nil
    }
    return Array(bytes[offset..<(offset + count)])
  }

  func write(offset: Int, bytes newBytes: [UInt8]) -> Bool {
    guard !failWrites, offset >= 0, offset <= self.bytes.count,
      newBytes.count <= self.bytes.count - offset
    else { return false }
    var written = newBytes
    if newBytes.count == 16, Array(newBytes[0..<8]) == Array(newBytes[8..<16]) {
      if dropNextCommit {
        dropNextCommit = false
        return true
      }
      if truncateNextCommit {
        written = Array(newBytes[0..<8])
        truncateNextCommit = false
      }
    }
    self.bytes.replaceSubrange(offset..<(offset + written.count), with: written)
    return true
  }

  func flushWrites() -> Bool {
    flushCount += 1
    return true
  }

  func zero() -> Bool {
    bytes = Array(repeating: 0, count: bytes.count)
    return true
  }

  func corruptByte(at offset: Int) {
    bytes[offset] ^= 0xA5
  }
}

func testVersion(_ version: String = "1.0") -> DriverVersionIdentity {
  DriverVersionIdentity(package: "test.driver", driver: "test", version: version)!
}

func testHandoff() -> RestartStateHandoffController {
  RestartStateHandoffController(memory: MemoryObjectHandle(rawValue: 77)!, byteCount: 4096)!
}

func testOrchestrator(
  node: UInt64 = 10, group: UInt64 = 70, process: UInt64 = 900, epoch: UInt64 = 1,
  budgetKind: DeviceRestartBudget = .storage
) -> DriverRestartOrchestrator {
  DriverRestartOrchestrator(
    node: node,
    initialLease: GroupLease(node: node, group: group, process: process, epoch: epoch),
    driverVersion: testVersion(), restartState: testHandoff(), budgetKind: budgetKind)!
}

func containsStart(_ effects: [DriverRestartEffect]) -> Bool {
  effects.contains { effect in
    if case .startReplacement = effect { return true }
    return false
  }
}

func startRequest(_ effects: [DriverRestartEffect]) -> RestartReplacementRequest? {
  for effect in effects {
    if case .startReplacement(let request) = effect { return request }
  }
  return nil
}

func scheduledDelay(_ effects: [DriverRestartEffect]) -> UInt64? {
  for effect in effects {
    if case .scheduleReplacement(_, let delay) = effect { return delay }
  }
  return nil
}
