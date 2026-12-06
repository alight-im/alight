import Tarboot
import TarwinBoot
import Testing

private struct CounterPort: TpmPort {
  var data = [UInt8](repeating: 0xaa, count: 64)
  var replies: [[UInt8]]
  var commands: [[UInt8]] = []
  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
  mutating func submit(_ size: UInt64) -> UInt64 {
    commands.append(Array(data[..<Int(size)]))
    let reply = replies.removeFirst()
    data.replaceSubrange(0..<reply.count, with: reply)
    return UInt64(reply.count)
  }
}

func admitInventory(
  archive: ArchiveBytes,
  store: inout TestSlotStore,
  recoveryRequested: Bool = false,
  securityFloor: UInt64? = 7,
  signatureValid: Bool = true,
  allowedKernelOptions: UInt64 = 0,
  flagBit: @escaping (UnsafeRawBufferPointer) -> UInt8? = inventoryFlagBit,
  digestCount: inout Int
) -> ProtectedBootSetAdmission {
  let nvme = Array("drivers/nvme".utf8)
  let ufs = Array("drivers/ufs".utf8)
  return nvme.withUnsafeBytes { first in
    ufs.withUnsafeBytes { second in
      let names = [first, second]
      return names.withUnsafeBufferPointer { drivers in
        var scratch = Array(repeating: UInt8(0), count: 4096)
        return scratch.withUnsafeMutableBytes { scratchBytes in
          admitSelectedBootSet(
            selection: selectProtectedBootSlot(&store, recoveryRequested: recoveryRequested),
            archive: archive,
            securityFloor: securityFloor,
            driverNames: drivers,
            scratch: scratchBytes,
            allowedKernelOptions: { allowedKernelOptions },
            flagBit: flagBit,
            archiveSignature: { source in
              signatureValid && source.byteCount() == archive.byteCount()
            },
            memberDigest: { source, offset, size, expected in
              digestCount += 1
              return inventoryMemberDigest(source, offset: offset, size: size, expected: expected)
            })
        }
      }
    }
  }
}

func admissionDrivers() -> [InventoryMember] {
  validInventoryDrivers().members
}

@Test func protectedAdmissionComposesSelectionAuthenticationAndRollbackPolicy() {
  var digestCount = 0
  var store = TestSlotStore(state: ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 3, confirmed: false),
    b: SlotState(tries: 0, confirmed: true)))
  let archive = inventoryArchive(extraMembers: admissionDrivers())

  let result = admitInventory(
    archive: archive, store: &store, digestCount: &digestCount)
  guard case .normal(.a, let bootSet) = result else {
    Issue.record("expected admitted A boot set")
    return
  }
  #expect(store.state?.active == 0)
  #expect(store.state?.a == SlotState(tries: 2, confirmed: false))
  #expect(store.state?.b == SlotState(tries: 0, confirmed: true))
  #expect(store.operations == ["read", "write", "read"])
  #expect(digestCount == 8)
  #expect(bootSet.configuration.securityVersion == 7)

  archive.data.withUnsafeBytes { bytes in
    let kernel = bootSet.kernelBytes(in: bytes)
    let configuration = bootSet.configurationBytes(in: bytes)
    #expect(kernel?.elementsEqual([1, 2, 3, 4]) == true)
    #expect(configuration?.starts(with: Array("{\"flags\":[]".utf8)) == true)
    let headerOnly = UnsafeRawBufferPointer(rebasing: bytes[..<24])
    #expect(bootSet.kernelBytes(in: headerOnly) == nil)

    var measuredCounts: [(Int, Int)] = []
    var archiveBaseMatched = false
    var configMatched = false
    let measured = measureAdmittedBootSet(result, archive: bytes) { set, config in
      measuredCounts.append((set.count, config.count))
      archiveBaseMatched = set.baseAddress == bytes.baseAddress
      configMatched = configuration != nil && config.baseAddress == configuration!.baseAddress
        && config.elementsEqual(configuration!)
      return true
    }
    #expect(measured?.path == .normal(.a))
    #expect(measuredCounts.count == 1)
    #expect(measuredCounts.first?.0 == bytes.count)
    #expect(measuredCounts.first?.1 == Int(bootSet.inventory.configuration.size))
    #expect(archiveBaseMatched && configMatched)

    var callsAfterFailure = 0
    #expect(measureAdmittedBootSet(result, archive: bytes) { _, _ in
      callsAfterFailure += 1
      return false
    } == nil)
    #expect(callsAfterFailure == 1)
  }
}

@Test func authenticationFailureStillConsumesTheRecordedAttempt() {
  var digestCount = 0
  var store = TestSlotStore(state: ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 3, confirmed: false),
    b: SlotState(tries: 3, confirmed: false)))
  let archive = inventoryArchive(extraMembers: admissionDrivers())

  let result = admitInventory(
    archive: archive, store: &store, signatureValid: false, digestCount: &digestCount)
  guard case .authenticationRefused(.archiveSignatureInvalid) = result else {
    Issue.record("expected an archive-signature refusal")
    return
  }
  #expect(store.state?.a.tries == 2)
  #expect(digestCount == 0)

  archive.data.withUnsafeBytes { bytes in
    var measurementCalled = false
    #expect(measureAdmittedBootSet(result, archive: bytes) { _, _ in
      measurementCalled = true
      return true
    } == nil)
    #expect(!measurementCalled)
  }
}

@Test func uncertainSelectionNeverInterpretsTheBootSet() {
  var digestCount = 0
  var store = TestSlotStore(
    state: ProtectedSlotConfiguration(
      active: 0,
      a: SlotState(tries: 3, confirmed: false),
      b: SlotState(tries: 3, confirmed: false)),
    writesSucceed: false)
  let archive = inventoryArchive(extraMembers: admissionDrivers())

  let result = admitInventory(archive: archive, store: &store, digestCount: &digestCount)
  #expect({
    if case .selectionUnavailable = result { return true }
    return false
  }())
  #expect(store.operations == ["read", "write"])
  #expect(store.state?.a.tries == 2)
  #expect(digestCount == 0)
}

@Test func protectedAdmissionRejectsRollbackMismatchAndMissingFloor() {
  var digestCount = 0
  func freshStore() -> TestSlotStore {
    TestSlotStore(state: ProtectedSlotConfiguration(
      active: 0,
      a: SlotState(tries: 3, confirmed: false),
      b: SlotState(tries: 0, confirmed: true)))
  }

  var store = freshStore()
  var archive = inventoryArchive(
    extraMembers: admissionDrivers(), securityVersion: 6)
  var result = admitInventory(archive: archive, store: &store, digestCount: &digestCount)
  #expect({
    if case .rollback = result { return true }
    return false
  }())
  #expect(store.state?.a.tries == 2)

  store = freshStore()
  archive = inventoryArchive(extraMembers: admissionDrivers(), slot: "B")
  result = admitInventory(archive: archive, store: &store, digestCount: &digestCount)
  #expect({
    if case .slotMismatch = result { return true }
    return false
  }())

  store = freshStore()
  archive = inventoryArchive(extraMembers: admissionDrivers())
  result = admitInventory(
    archive: archive, store: &store, securityFloor: nil, digestCount: &digestCount)
  #expect({
    if case .securityFloorUnavailable = result { return true }
    return false
  }())
}

@Test func protectedAdmissionRefusesDebugOnlyOptionsOnANonDebugImage() {
  func configuration(_ flags: String, _ options: String) -> InventoryMember {
    InventoryMember(
      path: "boot.json",
      payload: Array(
        "{\"flags\":[\(flags)],\"kernelOptions\":[\(options)],\"securityVersion\":7,\"slot\":\"A\"}".utf8))
  }
  func freshStore() -> TestSlotStore {
    TestSlotStore(state: ProtectedSlotConfiguration(
      active: 0,
      a: SlotState(tries: 3, confirmed: false),
      b: SlotState(tries: 0, confirmed: true)))
  }
  func debugFlagBit(_ bytes: UnsafeRawBufferPointer) -> UInt8? {
    guard bytes.count == 5 else { return nil }
    let debug: [UInt8] = [100, 101, 98, 117, 103]
    for index in 0..<5 where bytes[index] != debug[index] { return nil }
    return 0
  }

  var digestCount = 0
  var store = freshStore()
  let nonDebug = inventoryArchive(extraMembers: admissionDrivers() + [configuration("", "2")])
  let refused = admitInventory(
    archive: nonDebug, store: &store, allowedKernelOptions: 4,
    flagBit: debugFlagBit, digestCount: &digestCount)
  guard case .authenticationRefused(.debugOnlyKernelOptionsOnNonDebugImage) = refused else {
    Issue.record("expected exact debug-only-option refusal")
    return
  }
  #expect(store.state?.a.tries == 2)
  #expect(digestCount == 8)

  store = freshStore()
  digestCount = 0
  let debug = inventoryArchive(extraMembers: admissionDrivers() + [configuration("\"debug\"", "2,3")])
  let admitted = admitInventory(
    archive: debug, store: &store, allowedKernelOptions: 0xc,
    flagBit: debugFlagBit, digestCount: &digestCount)
  guard case .normal(.a, let bootSet) = admitted else {
    Issue.record("expected debug image with debug-only options to admit")
    return
  }
  #expect(bootSet.configuration.flags == debugImageBootFlag)
  #expect(bootSet.configuration.kernelOptions == 0xc)
}

@Test func recoveryAdmissionUsesRecoveryConfigurationWithoutTouchingCounters() {
  var digestCount = 0
  let initial = ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 3, confirmed: false),
    b: SlotState(tries: 0, confirmed: true))
  var store = TestSlotStore(state: initial)
  let archive = inventoryArchive(extraMembers: admissionDrivers(), slot: "recovery")

  let result = admitInventory(
    archive: archive, store: &store, recoveryRequested: true, digestCount: &digestCount)
  guard case .recovery(let bootSet) = result else {
    Issue.record("expected an admitted recovery boot set")
    return
  }
  #expect(bootSet.configuration.slot == 2)
  #expect(store.state == initial)
  #expect(store.operations.isEmpty)
}

@available(macOS 26, *)
private func inlineBytes(_ value: borrowing InlineArray<32, UInt8>) -> [UInt8] {
  var result: [UInt8] = []
  for index in 0..<32 { result.append(value[index]) }
  return result
}

@available(macOS 26, *)
@Test func diceMeasurementDerivesFromExactArchiveThenConfiguration() {
  var digestCount = 0
  var store = TestSlotStore(state: ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 0, confirmed: true),
    b: SlotState(tries: 3, confirmed: false)))
  let archive = inventoryArchive(extraMembers: admissionDrivers())
  let admission = admitInventory(
    archive: archive, store: &store, digestCount: &digestCount)
  var current = InlineArray<32, UInt8>(repeating: 0x42)

  archive.data.withUnsafeBytes { bytes in
    guard let result = measureAdmittedBootSetForDice(
      admission, archive: bytes, currentCompoundID: current)
    else {
      Issue.record("expected DICE measurement")
      return
    }
    #expect(result.measured.path == .normal(.a))
    guard case .normal(_, let bootSet) = admission,
      let configuration = bootSet.configurationBytes(in: bytes),
      let archiveDigest = bootMeasurementSHA256(bytes),
      let configurationDigest = bootMeasurementSHA256(configuration)
    else {
      Issue.record("missing independent measurement input")
      return
    }
    let expected = deriveDiceCompoundID(
      current: current,
      bootSetDigest: archiveDigest,
      bootConfigurationDigest: configurationDigest)
    let reversed = deriveDiceCompoundID(
      current: current,
      bootSetDigest: configurationDigest,
      bootConfigurationDigest: archiveDigest)
    #expect(inlineBytes(result.nextCompoundID) == inlineBytes(expected))
    #expect(inlineBytes(result.nextCompoundID) != inlineBytes(reversed))

    let empty = InlineArray<32, UInt8>(repeating: 0)
    #expect(measureAdmittedBootSetForDice(
      admission, archive: UnsafeRawBufferPointer(start: nil, count: 0),
      currentCompoundID: empty) == nil)
  }
  for index in 0..<32 { current[index] = 0 }
}

@Test func confirmedAdmissionAdvancesTheFloorOnlyForTheSameAuthenticatedSlot() {
  var digestCount = 0
  var store = TestSlotStore(state: ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 0, confirmed: true),
    b: SlotState(tries: 3, confirmed: false)))
  let archive = inventoryArchive(extraMembers: admissionDrivers())
  let admission = admitInventory(
    archive: archive, store: &store, securityFloor: 5, digestCount: &digestCount)
  guard case .normal(.a, _) = admission else {
    Issue.record("expected confirmed A admission")
    return
  }

  let name = (0..<32).map(UInt8.init)
  let publicArea: [UInt8] = [128,1,0,0,0,62,0,0,0,0,0,14,1,128,240,1,0,11,98,4,0,17,0,0,0,8,0,34,0,11]
    + name
  func counterValue(_ floor: UInt64) -> [UInt8] {
    [128,2,0,0,0,29,0,0,0,0,0,0,0,10,0,8]
      + (0..<8).map { UInt8(truncatingIfNeeded: floor >> (56 - 8 * $0)) }
      + [0,0,1,0,0]
  }
  let incrementOK: [UInt8] = [128,2,0,0,0,19,0,0,0,0,0,0,0,0,0,0,0,0,0]
  var port = CounterPort(replies: [
    publicArea, counterValue(5), incrementOK,
    publicArea, counterValue(6), incrementOK,
    publicArea, counterValue(7),
  ])
  let authorization: [UInt8] = [0x11, 0x22]
  let advance = name.withUnsafeBytes { counterName in
    authorization.withUnsafeBytes { auth in
      advanceConfirmedBootFloor(
        for: admission, store: &store, port: &port, index: 0x0180_f001,
        name: counterName, platformAuthorization: auth, incrementBudget: 2)
    }
  }
  #expect(advance == .floorAtConfirmedVersion)
  #expect(port.commands.count == 8)
  #expect(port.data.allSatisfy { $0 == 0 })
  #expect(store.operations == ["read", "read"])

  var unconfirmedStore = TestSlotStore(state: ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 2, confirmed: false),
    b: SlotState(tries: 3, confirmed: false)))
  var unusedPort = CounterPort(replies: [])
  let notConfirmed = name.withUnsafeBytes { counterName in
    authorization.withUnsafeBytes { auth in
      advanceConfirmedBootFloor(
        for: admission, store: &unconfirmedStore, port: &unusedPort, index: 0x0180_f001,
        name: counterName, platformAuthorization: auth, incrementBudget: 2)
    }
  }
  #expect(notConfirmed == .notConfirmed)
  #expect(unusedPort.commands.isEmpty)

  var wrongSlotStore = TestSlotStore(state: ProtectedSlotConfiguration(
    active: 1,
    a: SlotState(tries: 0, confirmed: true),
    b: SlotState(tries: 0, confirmed: true)))
  let mismatch = name.withUnsafeBytes { counterName in
    authorization.withUnsafeBytes { auth in
      advanceConfirmedBootFloor(
        for: admission, store: &wrongSlotStore, port: &unusedPort, index: 0x0180_f001,
        name: counterName, platformAuthorization: auth, incrementBudget: 2)
    }
  }
  #expect(mismatch == .slotStateUnavailable)
  #expect(unusedPort.commands.isEmpty)

  var recoveryStore = TestSlotStore(state: nil)
  var recoveryDigests = 0
  let recovery = admitInventory(
    archive: inventoryArchive(extraMembers: admissionDrivers(), slot: "recovery"),
    store: &recoveryStore, recoveryRequested: true, digestCount: &recoveryDigests)
  let inadmissible = name.withUnsafeBytes { counterName in
    authorization.withUnsafeBytes { auth in
      advanceConfirmedBootFloor(
        for: recovery, store: &recoveryStore, port: &unusedPort, index: 0x0180_f001,
        name: counterName, platformAuthorization: auth, incrementBudget: 2)
    }
  }
  #expect(inadmissible == .inadmissible)
  #expect(unusedPort.commands.isEmpty)
}

@Test func bootAndUpdateFallbackConvergesAcrossExhaustedAttempts() {
  var digestCount = 0
  var store = TestSlotStore(state: ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 2, confirmed: false),
    b: SlotState(tries: 1, confirmed: false)))
  let badA = inventoryArchive(extraMembers: admissionDrivers(), slot: "A")
  let goodB = inventoryArchive(extraMembers: admissionDrivers(), slot: "B")

  for remaining in [UInt8(1), UInt8(0)] {
    let failed = admitInventory(
      archive: badA, store: &store, signatureValid: false, digestCount: &digestCount)
    guard case .authenticationRefused(.archiveSignatureInvalid) = failed else {
      Issue.record("expected each bad A image to fail authentication")
      return
    }
    #expect(store.state?.a.tries == remaining)
  }

  var result = admitInventory(archive: goodB, store: &store, digestCount: &digestCount)
  guard case .normal(.b, _) = result else {
    Issue.record("expected fallback to B after A exhausted its tries")
    return
  }
  #expect(store.state?.active == 1)
  #expect(store.state?.b == SlotState(tries: 0, confirmed: false))
  #expect(confirmProtectedBootSuccess(&store, slot: .b) == .confirmed)
  #expect(store.state?.b == SlotState(tries: 0, confirmed: true))

  let operationsBeforeReboot = store.operations
  result = admitInventory(archive: goodB, store: &store, digestCount: &digestCount)
  guard case .normal(.b, _) = result else {
    Issue.record("expected confirmed B to keep booting")
    return
  }
  #expect(store.state?.b == SlotState(tries: 0, confirmed: true))
  #expect(store.operations == operationsBeforeReboot + ["read"])
}
