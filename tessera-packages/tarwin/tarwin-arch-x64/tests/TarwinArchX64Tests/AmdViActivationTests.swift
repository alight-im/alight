import Foundation
import Testing

@testable import TarwinArchX64

private func activationFeatures(
  pageRequests: Bool = true,
  enhancedPageRequests: Bool = true,
  x2APIC: Bool = true,
  guestTranslationEvidence: Bool = true
) -> X64AmdViFeatures? {
  var raw = UInt64(1) << 6  // INVALIDATE_IOMMU_ALL is mandatory evidence.
  if guestTranslationEvidence {
    raw |= UInt64(1) << 4  // guest/PASID translation
    raw |= UInt64(1) << 37  // PASID-zero routing
    raw |= UInt64(1) << 48  // guest I/O translation support
  }
  raw |= UInt64(19) << 32  // twenty PASID bits, architecturally encoded minus one
  raw |= UInt64(1) << 12  // five-level guest translation input evidence
  raw |= UInt64(1) << 14  // one additional PASID-table level
  if pageRequests { raw |= UInt64(1) << 1 }
  if enhancedPageRequests { raw |= UInt64(1) << 50 }
  if x2APIC { raw |= UInt64(1) << 2 | UInt64(1) << 7 }
  return X64AmdViFeatures(rawValue: raw)
}

private func activationControl(
  pageRequestService: Bool = true,
  x2APICInterruptRemapping: Bool = true,
  interruptTables2K: Bool = false
) -> X64AmdViControl? {
  X64AmdViControl.supportedRunningImage(
    preserving: UInt64(1) << 8,
    invalidationTimeout: .oneSecond,
    eventInterrupt: true,
    completionWaitInterrupt: true,
    pageRequestService: pageRequestService,
    guestTranslation: true,
    x2APICInterruptRemapping: x2APICInterruptRemapping,
    enhancedPageRequests: pageRequestService,
    interruptTables2K: interruptTables2K)
}

private func activationPlan(
  pageRequestService: Bool = true,
  initialControl: UInt64 = UInt64(1) << 8,
  initialStatus: UInt64 = 0,
  registerExtentBytes: UInt32 = 0x2040,
  devicePhysical: UInt64 = 0x10_0000,
  commandPhysical: UInt64 = 0x30_0000,
  eventPhysical: UInt64 = 0x30_1000,
  pageRequestPhysical: UInt64 = 0x30_3000,
  control: X64AmdViControl? = activationControl(),
  features: X64AmdViFeatures? = activationFeatures(),
  extendedFeatures2: X64AmdViExtendedFeatures2? = nil
) -> X64AmdViColdActivationPlan? {
  guard let deviceTable = X64AmdViDeviceTableBase(physical: devicePhysical, bytes: 0x20_0000),
    let commandRing = X64AmdViRingBase(physical: commandPhysical, lengthCode: 8),
    let eventRing = X64AmdViRingBase(physical: eventPhysical, lengthCode: 8),
    let pageRequestRing = X64AmdViRingBase(physical: pageRequestPhysical, lengthCode: 8),
    let control,
    let features
  else { return nil }
  return X64AmdViColdActivationPlan(
    initialControl: initialControl,
    initialStatus: initialStatus,
    registerExtentBytes: registerExtentBytes,
    features: features,
    extendedFeatures2: extendedFeatures2,
    deviceTable: deviceTable,
    highestDeviceID: 0xffff,
    commandRing: commandRing,
    eventRing: eventRing,
    pageRequestRing: pageRequestService ? pageRequestRing : nil,
    control: control)
}

@Test func amdViDeviceTableBaseEncodesArchitecturalSizeAndCoverageExactly() {
  guard let minimum = X64AmdViDeviceTableBase(physical: 0x1000, bytes: 4096) else {
    Issue.record("the minimum one-page device table was rejected")
    return
  }
  #expect(minimum.rawValue == 0x1000)
  #expect(minimum.entries == 128)
  #expect(minimum.contains(device: 127))
  #expect(!minimum.contains(device: 128))
  #expect(X64AmdViDeviceTableBase(rawValue: minimum.rawValue) == minimum)

  guard let maximum = X64AmdViDeviceTableBase(physical: 0x20_0000, bytes: 0x20_0000)
  else {
    Issue.record("the maximum complete device table was rejected")
    return
  }
  #expect(maximum.rawValue & 0x1ff == 0x1ff)
  #expect(maximum.entries == 65536)
  #expect(maximum.contains(device: 0xffff))
  #expect(X64AmdViDeviceTableBase(rawValue: maximum.rawValue) == maximum)

  #expect(X64AmdViDeviceTableBase(physical: 0, bytes: 4096) == nil)
  #expect(X64AmdViDeviceTableBase(physical: 0x1800, bytes: 4096) == nil)
  #expect(X64AmdViDeviceTableBase(physical: 0x1000, bytes: 0) == nil)
  #expect(X64AmdViDeviceTableBase(physical: 0x1000, bytes: 8191) == nil)
  #expect(X64AmdViDeviceTableBase(physical: 0x1000, bytes: 0x20_1000) == nil)
  #expect(X64AmdViDeviceTableBase(rawValue: maximum.rawValue | UInt64(1) << 9) == nil)
  #expect(X64AmdViDeviceTableBase(rawValue: maximum.rawValue | UInt64(1) << 52) == nil)
  #expect(X64AmdViDeviceTableBase(rawValue: 0) == nil)
}

@Test func amdViColdActivationProgramOrdersEveryWriteReadbackAndRunningPoll() {
  guard let plan = activationPlan() else {
    Issue.record("a coherent enhanced page-request activation plan was rejected")
    return
  }
  #expect(plan.operationCount == 25)
  #expect(plan.operation(at: -1) == nil)
  #expect(plan.operation(at: 25) == nil)

  let expected: [(Int, UInt32, UInt64)] = [
    (0, X64AmdViRegister.deviceTableBase, plan.deviceTable.rawValue),
    (2, X64AmdViRegister.commandBufferBase, plan.commandRing.rawValue),
    (4, X64AmdViRegister.commandHead, 0),
    (6, X64AmdViRegister.commandTail, 0),
    (8, X64AmdViRegister.eventLogBase, plan.eventRing.rawValue),
    (10, X64AmdViRegister.eventHead, 0),
    (12, X64AmdViRegister.eventTail, 0),
    (14, X64AmdViRegister.pageRequestLogBase, plan.pageRequestRing?.rawValue ?? 0),
    (16, X64AmdViRegister.pageRequestHead, 0),
    (18, X64AmdViRegister.pageRequestTail, 0),
    (20, X64AmdViRegister.control, plan.control.rawValue),
    (22, X64AmdViRegister.control, plan.control.withUnitEnabled().rawValue),
  ]
  for (index, register, value) in expected {
    #expect(
      plan.operation(at: index)
        == X64AmdViActivationOperation(register: register, kind: .write(value)))
    #expect(
      plan.operation(at: index + 1)
        == X64AmdViActivationOperation(register: register, kind: .verify(value)))
  }
  #expect(
    plan.operation(at: 24)
      == X64AmdViActivationOperation(
        register: X64AmdViRegister.status,
        kind: .pollRunning(
          X64AmdViStatus.eventLogRunning | X64AmdViStatus.commandBufferRunning
            | X64AmdViStatus.pageRequestsRunning)))
}

@Test func amdViColdActivationOmitsPageRequestRegistersExactlyWithoutThatService() {
  guard let control = activationControl(pageRequestService: false),
    let plan = activationPlan(pageRequestService: false, control: control)
  else {
    Issue.record("a coherent activation plan without page requests was rejected")
    return
  }
  #expect(plan.operationCount == 19)
  #expect(
    plan.operation(at: 14)
      == X64AmdViActivationOperation(
        register: X64AmdViRegister.control, kind: .write(control.rawValue)))
  #expect(
    plan.operation(at: 15)
      == X64AmdViActivationOperation(
        register: X64AmdViRegister.control, kind: .verify(control.rawValue)))
  #expect(
    plan.operation(at: 16)
      == X64AmdViActivationOperation(
        register: X64AmdViRegister.control,
        kind: .write(control.withUnitEnabled().rawValue)))
  #expect(
    plan.operation(at: 17)
      == X64AmdViActivationOperation(
        register: X64AmdViRegister.control,
        kind: .verify(control.withUnitEnabled().rawValue)))
  #expect(
    plan.operation(at: 18)
      == X64AmdViActivationOperation(
        register: X64AmdViRegister.status,
        kind: .pollRunning(
          X64AmdViStatus.eventLogRunning | X64AmdViStatus.commandBufferRunning)))
}

@Test func amdViColdActivationRefusesLiveFirmwareOwnershipBeforeAnyWrite() {
  for dynamicBit in [
    X64AmdViControl.unitEnable,
    X64AmdViControl.eventLogEnable,
    X64AmdViControl.commandBufferEnable,
    X64AmdViControl.pageRequestLogEnable,
    X64AmdViControl.pageRequestsEnable,
    X64AmdViControl.guestTranslationEnable,
  ] {
    #expect(activationPlan(initialControl: dynamicBit) == nil)
  }
  for runningBit in [
    X64AmdViStatus.eventLogRunning,
    X64AmdViStatus.commandBufferRunning,
    X64AmdViStatus.pageRequestsRunning,
    X64AmdViStatus.guestAPICLogRunning,
  ] {
    #expect(activationPlan(initialStatus: runningBit) == nil)
  }
  #expect(activationPlan() != nil)
}

@Test func amdViColdActivationRejectsOverlappingMachineMemoryExtents() {
  // The last device-table page overlaps the command ring's first page.
  #expect(
    activationPlan(devicePhysical: 0x10_0000, commandPhysical: 0x2f_f000) == nil)
  #expect(
    activationPlan(commandPhysical: 0x30_0000, eventPhysical: 0x30_0000) == nil)
  #expect(
    activationPlan(eventPhysical: 0x30_1000, pageRequestPhysical: 0x30_1000) == nil)
  // Adjacent extents do not overlap and remain admissible.
  #expect(
    activationPlan(commandPhysical: 0x30_0000, eventPhysical: 0x30_1000,
      pageRequestPhysical: 0x30_2000) != nil)
}

@Test func amdViColdActivationRequiresEvidenceForEverySelectedCapability() {
  guard let noEnhanced = activationFeatures(enhancedPageRequests: false),
    let noX2 = activationFeatures(x2APIC: false),
    let noPPR = activationFeatures(pageRequests: false),
    let noGuestTranslation = activationFeatures(guestTranslationEvidence: false)
  else { return }
  #expect(activationPlan(features: noEnhanced) == nil)
  #expect(activationPlan(features: noX2) == nil)
  #expect(activationPlan(features: noPPR) == nil)
  #expect(activationPlan(features: noGuestTranslation) == nil)
  #expect(activationPlan(registerExtentBytes: 0x2038) == nil)

  guard let noPageControl = activationControl(pageRequestService: false) else { return }
  #expect(activationPlan(pageRequestService: true, control: noPageControl) == nil)

  guard let interrupt2K = activationControl(interruptTables2K: true),
    let efr2Legacy = X64AmdViExtendedFeatures2(rawValue: 0),
    let efr22K = X64AmdViExtendedFeatures2(rawValue: UInt64(1) << 8)
  else { return }
  #expect(
    activationPlan(control: interrupt2K, extendedFeatures2: nil) == nil)
  #expect(
    activationPlan(control: interrupt2K, extendedFeatures2: efr2Legacy) == nil)
  #expect(
    activationPlan(control: interrupt2K, extendedFeatures2: efr22K) != nil)
}

@Test func amdViColdActivationOperationLookupCostDoesNotGrowWithProgramHistory() {
  guard let plan = activationPlan() else { return }
  func lookups(_ count: Int) {
    var checksum = UInt64(0)
    for index in 0..<count {
      if let operation = plan.operation(at: index % plan.operationCount) {
        checksum &+= UInt64(operation.register)
      }
    }
    #expect(checksum != 0)
  }

  lookups(4096)
  let early = ContinuousClock().measure { lookups(2048) }
  lookups(131072)
  let late = ContinuousClock().measure { lookups(2048) }
  #expect(late < early * 8 + .milliseconds(5))
}
