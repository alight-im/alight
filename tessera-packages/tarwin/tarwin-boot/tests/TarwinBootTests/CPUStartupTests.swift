import TarwinBoot
import Testing

private func startupMADT(_ records: [UInt8]) -> [UInt8] {
  var table = Array(repeating: UInt8(0), count: 44) + records
  table.replaceSubrange(0..<4, with: "APIC".utf8)
  for i in 0..<4 { table[4 + i] = UInt8(truncatingIfNeeded: table.count >> (8 * i)) }
  table[8] = 5
  table[9] = 0 &- table.reduce(0, &+)
  return table
}

private func localAPIC(_ id: UInt8) -> [UInt8] {
  [0, 8, id, id, 1, 0, 0, 0]
}

private func startupFeatures(_ features: [CPUStartupSecurityFeature]) -> CPUStartupSecurityFeatureSet {
  var set = CPUStartupSecurityFeatureSet()
  for feature in features { set.insert(feature) }
  return set
}

private func x64Inventory(_ ids: [UInt8]) -> [FirmwareProcessor]? {
  var output = Array(repeating: FirmwareProcessor.empty, count: ids.count)
  return output.withUnsafeMutableBufferPointer { storage in
    guard let count = madtProcessors(
      HostBytes(startupMADT(ids.flatMap(localAPIC))), family: .x64, into: storage)
    else { return nil }
    return Array(storage.prefix(count))
  }
}

@Test func requiredSecurityFeatureSetsMatchArchitecture() {
  let arm = CPUStartupSecurityFeatureSet.required(for: .arm64)
  #expect(arm.contains(.pan) && arm.contains(.bti) && arm.contains(.pacKeys))
  #expect(!arm.contains(.cet) && !arm.contains(.zicfiss))

  let x64 = CPUStartupSecurityFeatureSet.required(for: .x64)
  #expect(x64.contains(.cet) && x64.contains(.smep))
  #expect(x64.contains(.smap) && x64.contains(.umip))
  #expect(!x64.contains(.pan) && !x64.contains(.zicfilp))

  let rv64 = CPUStartupSecurityFeatureSet.required(for: .rv64)
  #expect(rv64.contains(.zicfiss) && rv64.contains(.zicfilp))
  #expect(!rv64.contains(.pacKeys) && !rv64.contains(.smap))
}

@Test func psciVersionRequiresTheTarwinFloor() {
  #expect(validTarwinPSCIVersion(0x0001_0001))
  #expect(validTarwinPSCIVersion(0x0001_0002))
  #expect(validTarwinPSCIVersion(0x0002_0000))
  #expect(!validTarwinPSCIVersion(0x0001_0000))
  #expect(!validTarwinPSCIVersion(0x0000_ffff))
  #expect(!validTarwinPSCIVersion(0x8000_0000))
  #expect(!validTarwinPSCIVersion(0xffff_ffff))
}

@Test func secondaryStartupRequiresSecurityBeforeKernelEntry() throws {
  let inventory = try #require(x64Inventory([11, 22, 33]))
  var states = [UInt8](repeating: 0xEE, count: inventory.count)
  try inventory.withUnsafeBufferPointer { processors in
    try states.withUnsafeMutableBufferPointer { state in
      var controller = try #require(
        CPUStartupController(
          family: .x64, transport: .x64InitSipiSipi, processors: processors,
          states: state, bootHardwareID: 11))
      #expect(controller.bootIndex == 0)
      #expect(!controller.allSecondaryKernelsEntered())

      let firstCandidate = controller.nextStartup()
      let first = try #require(firstCandidate)
      #expect(first.inventoryIndex == 1 && first.hardwareID == 22 && first.acpiUID == 22)
      let earlyEntry = controller.enterKernel(first)
      #expect(!earlyEntry, "kernel entry before security evidence is forbidden")
      let incomplete = startupFeatures([.cet, .smep, .smap])
      let incompleteSecurity = controller.securityFeaturesReady(first, features: incomplete)
      #expect(!incompleteSecurity, "missing UMIP evidence cannot admit the CPU")
      let required = CPUStartupSecurityFeatureSet.required(for: .x64)
      #expect(required.contains(.cet) && required.contains(.smep))
      #expect(required.contains(.smap) && required.contains(.umip))
      let wrongSecurity = controller.securityFeaturesReady(
        CPUStartupRequest(inventoryIndex: 1, hardwareID: 33, acpiUID: 33), features: required)
      #expect(!wrongSecurity)
      let firstSecurity = controller.securityFeaturesReady(first, features: required)
      #expect(firstSecurity)
      let repeatedSecurity = controller.securityFeaturesReady(first, features: required)
      #expect(!repeatedSecurity, "security publication is a one-shot transition")
      let firstEntry = controller.enterKernel(first)
      #expect(firstEntry)
      #expect(!controller.allSecondaryKernelsEntered())

      let secondCandidate = controller.nextStartup()
      let second = try #require(secondCandidate)
      #expect(second.inventoryIndex == 2 && second.hardwareID == 33)
      let drained = controller.nextStartup()
      #expect(drained == nil)
      #expect(controller.issueComplete)
      let secondSecurity = controller.securityFeaturesReady(second, features: required)
      #expect(secondSecurity)
      let secondEntry = controller.enterKernel(second)
      #expect(secondEntry)
      #expect(controller.allSecondaryKernelsEntered())
    }
  }
}

@Test func startupInventoryAndTransportValidationFailClosed() throws {
  let inventory = try #require(x64Inventory([11, 22]))
  var states = [UInt8](repeating: 0, count: inventory.count)
  try inventory.withUnsafeBufferPointer { processors in
    try states.withUnsafeMutableBufferPointer { state in
      #expect(
        CPUStartupController(
          family: .x64, transport: .psciCPUOn, processors: processors,
          states: state, bootHardwareID: 11) == nil)
      #expect(
        CPUStartupController(
          family: .x64, transport: .sbiHartStart, processors: processors,
          states: state, bootHardwareID: 11) == nil)
      #expect(
        CPUStartupController(
          family: .x64, transport: .x64AcpiWakeupMailbox, processors: processors,
          states: state, bootHardwareID: 33) == nil)
      var short = [UInt8](repeating: 0, count: 1)
      #expect(
        short.withUnsafeMutableBufferPointer { shortState in
          CPUStartupController(
            family: .x64, transport: .x64InitSipiSipi, processors: processors,
            states: shortState, bootHardwareID: 11)
        } == nil)
    }
  }
}

@Test func bootIdentityAndSingleProcessorValidation() throws {
  let duplicate = try #require(x64Inventory([11, 22]))
  var states = [UInt8](repeating: 0, count: duplicate.count)
  try duplicate.withUnsafeBufferPointer { processors in
    try states.withUnsafeMutableBufferPointer { state in
      #expect(
        CPUStartupController(
          family: .x64, transport: .x64InitSipiSipi, processors: processors,
          states: state, bootHardwareID: 22) != nil)
    }
  }

  let single = try #require(x64Inventory([11]))
  var one = [UInt8](repeating: 0, count: 1)
  try single.withUnsafeBufferPointer { processors in
    try one.withUnsafeMutableBufferPointer { state in
      var controller = try #require(
        CPUStartupController(
          family: .x64, transport: .x64InitSipiSipi, processors: processors,
          states: state, bootHardwareID: 11))
      let noSecondary = controller.nextStartup()
      #expect(noSecondary == nil)
      #expect(controller.issueComplete)
      #expect(controller.allSecondaryKernelsEntered())
    }
  }
}
