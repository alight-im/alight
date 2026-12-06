import XCTest
@testable import TarwinHVNested

final class FlatMemory: NestedPhysicalMemory, NestedByteMemory {
  var bytes: [UInt8]
  var failingStores = Set<UInt64>()
  var failingByteStores = Set<UInt64>()

  init(size: Int) {
    bytes = [UInt8](repeating: 0, count: size)
  }

  func load64(_ hostAddress: UInt64) -> UInt64? {
    guard hostAddress & 7 == 0, hostAddress < UInt64(bytes.count), hostAddress + 8 <= UInt64(bytes.count)
    else { return nil }
    var value: UInt64 = 0
    for index in 0..<8 { value |= UInt64(bytes[Int(hostAddress) + index]) << UInt64(index * 8) }
    return value
  }

  func store64(_ hostAddress: UInt64, _ value: UInt64) -> Bool {
    guard hostAddress & 7 == 0, hostAddress < UInt64(bytes.count), hostAddress + 8 <= UInt64(bytes.count),
      !failingStores.contains(hostAddress)
    else { return false }
    for index in 0..<8 { bytes[Int(hostAddress) + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
    return true
  }

  func atomicOr64(_ hostAddress: UInt64, _ bits: UInt64) -> Bool {
    guard let old = load64(hostAddress) else { return false }
    return store64(hostAddress, old | bits)
  }

  func atomicUpdate64(_ hostAddress: UInt64, setBits: UInt64, clearBits: UInt64) -> Bool {
    guard let old = load64(hostAddress) else { return false }
    return store64(hostAddress, (old | setBits) & ~clearBits)
  }

  func loadBytes(_ hostAddress: UInt64, width: Int) -> UInt64? {
    guard width > 0, width <= 8, hostAddress < UInt64(bytes.count),
      hostAddress + UInt64(width) <= UInt64(bytes.count)
    else { return nil }
    var value: UInt64 = 0
    for index in 0..<width { value |= UInt64(bytes[Int(hostAddress) + index]) << UInt64(index * 8) }
    return value
  }

  func storeBytes(_ hostAddress: UInt64, width: Int, value: UInt64) -> Bool {
    guard width > 0, width <= 8, hostAddress < UInt64(bytes.count),
      hostAddress + UInt64(width) <= UInt64(bytes.count),
      !failingByteStores.contains(hostAddress)
    else { return false }
    for index in 0..<width {
      bytes[Int(hostAddress) + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
    return true
  }

  func writeBytes(_ address: UInt64, _ values: [UInt8]) {
    for (index, value) in values.enumerated() { bytes[Int(address) + index] = value }
  }

  func writeInstruction(_ address: UInt64, _ instruction: TVISAInstruction) {
    let (low, high) = instruction.encoded
    _ = storeBytes(address, width: 8, value: low)
    _ = storeBytes(address + 8, width: 8, value: high)
  }

  func readWord(_ address: UInt64) -> UInt64 {
    load64(address) ?? .max
  }
}

struct FlatStage2: NestedStageTwoSpace {
  var pageBytes: UInt64 = 4096
  var entries: [UInt64: (host: UInt64, permissions: NestedPermissions)] = [:]

  mutating func map(
    intermediate: UInt64, host: UInt64, length: UInt64,
    permissions: NestedPermissions = .all
  ) {
    var page = intermediate
    let end = intermediate + length
    while page < end {
      entries[page / pageBytes] = (
        host + (page - intermediate), permissions)
      page += pageBytes
    }
  }

  mutating func unmap(intermediate: UInt64, length: UInt64) {
    var page = intermediate
    let end = intermediate + length
    while page < end {
      entries.removeValue(forKey: page / pageBytes)
      page += pageBytes
    }
  }

  func translate(
    intermediateAddress: UInt64, operation: NestedMemoryOperation
  ) -> NestedStageTwoOutcome {
    let key = intermediateAddress / pageBytes
    guard let entry = entries[key] else { return .missing(intermediateAddress: intermediateAddress) }
    let required: NestedPermissions
    switch operation {
    case .read: required = .read
    case .write: required = .write
    case .execute: required = .execute
    }
    guard entry.permissions.contains(required) else {
      return .permission(intermediateAddress: intermediateAddress, operation: operation)
    }
    return .translated(
      hostAddress: entry.host + intermediateAddress % pageBytes,
      permissions: entry.permissions)
  }
}

struct TestHardware: TVISAHardware {
  var counter: UInt64 = 0
  var cancel = false
  /// When set, the cancel answer is false until this many cancel checks have
  /// been consumed, letting a test latch cancellation inside a nested run
  /// rather than before the first outer instruction.
  var cancelAfterChecks: Int? = nil
  var cancelChecks = 0
  var physicalInterrupt = false
  var fileInterrupts: [UInt32] = []
  var trainedTargets: [UInt64] = []
  var bufferData: UInt64 = 0
  var predictorTarget: UInt64 = 0
  var attestationAvailable = false
  var attestationRefusesPrincipal = false
  var attestationUnsupportedGuest: UInt64? = nil
  var attestedGuests: [UInt64] = []
  var attestedChallenges: [TVISAAttestationChallenge] = []

  mutating func supportsConfidentialAttestation(guest: UInt64) -> Bool {
    if let unsupported = attestationUnsupportedGuest, guest == unsupported { return false }
    return attestationAvailable
  }

  mutating func machineCounter() -> UInt64 { counter }
  mutating func trainPredictor(guest: UInt64, target: UInt64) { trainedTargets.append(target) }
  mutating func leaveDataInBuffers(_ value: UInt64, guest: UInt64) { bufferData = value }
  mutating func sampleBuffers(guest: UInt64) -> UInt64 { bufferData }
  mutating func samplePredictor(guest: UInt64) -> UInt64 { predictorTarget }
  mutating func physicalInterruptPending() -> Bool { physicalInterrupt }
  mutating func consumeCancelRequest() -> Bool {
    cancelChecks += 1
    if let cancelAfterChecks, cancelChecks <= cancelAfterChecks { return false }
    let value = cancel
    cancel = false
    return value
  }
  mutating func hasFileInterrupt() -> Bool { !fileInterrupts.isEmpty }
  mutating func claimFileInterrupt() -> UInt32? {
    fileInterrupts.isEmpty ? nil : fileInterrupts.removeFirst()
  }

  mutating func attestationReport(
    guest: UInt64, challenge: TVISAAttestationChallenge
  ) -> TVISAAttestationReport? {
    guard attestationAvailable, !attestationRefusesPrincipal else { return nil }
    attestedGuests.append(guest)
    attestedChallenges.append(challenge)
    var measurement = InlineArray<32, UInt8>(repeating: 0)
    var authentication = InlineArray<32, UInt8>(repeating: 0)
    for index in 0..<32 {
      measurement[index] = UInt8(index ^ 0x5a)
      authentication[index] = challenge[index] &+ UInt8(index)
    }
    return TVISAAttestationReport(
      measurement: measurement, challenge: challenge, authentication: authentication)
  }
}

func makeIdentityMachine(
  memorySize: Int = 1 << 20,
  limit: UInt64 = 1 << 20
) -> (FlatMemory, FlatStage2) {
  let memory = FlatMemory(size: memorySize)
  var stage2 = FlatStage2()
  stage2.map(intermediate: 0, host: 0, length: limit)
  return (memory, stage2)
}

func controlWord(
  architecture: NestedArchitecture,
  interruptsMasked: Bool = true,
  portIO: Bool = false,
  maintenance: Bool = false,
  supervisor: Bool = false,
  nestedExposed: Bool = false
) -> UInt64 {
  var value = NestedRegisterLayout.version
    | (UInt64(architecture.rawValue) + 1) << NestedRegisterLayout.architectureShift
  if interruptsMasked { value |= NestedRegisterLayout.interruptsMasked }
  if portIO { value |= NestedRegisterLayout.portIO }
  if maintenance { value |= NestedRegisterLayout.maintenance }
  if supervisor { value |= NestedRegisterLayout.supervisor }
  if nestedExposed { value |= NestedRegisterLayout.nestedExposed }
  return value
}
