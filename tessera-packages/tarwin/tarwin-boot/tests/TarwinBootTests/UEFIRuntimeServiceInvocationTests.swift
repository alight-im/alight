@testable import TarwinBoot
import Testing

private func invocationTable(absent absentService: UEFIRuntimeService? = nil) -> UEFIRuntimeServiceTable {
  var entryPoints = InlineArray<14, UInt64>(repeating: 0)
  for raw in UInt8(0)..<UInt8(14) {
    entryPoints[Int(raw)] = 0x5000 + UInt64(raw) * 16
  }
  if let absentService {
    entryPoints[Int(absentService.rawValue)] = 0
  }
  return UEFIRuntimeServiceTable(
    entryPoints: entryPoints, revision: UInt32(2 << 16),
    systemTableAddress: 0x100, systemTableBytes: 120,
    runtimeTableAddress: 0x200, runtimeTableBytes: 24 + 14 * 8)
}

private func zeroInvoker(
  _ entry: UInt64, _ arg0: UInt64, _ arg1: UInt64,
  _ arg2: UInt64, _ arg3: UInt64, _ arg4: UInt64
) -> UInt64 {
  0
}

@Test func timeInvocationUsesTheAdmittedEntryAndExactArgumentOrder() {
  let caller = UEFIRuntimeServiceCaller(table: invocationTable())
  var observed: [UInt64] = []
  let result = caller.getTime(time: 0x1000, capabilities: 0x2000) {
    entry, arg0, arg1, arg2, arg3, arg4 in
    observed = [entry, arg0, arg1, arg2, arg3, arg4]
    return UEFIStatus.warnStaleData.rawValue
  }
  #expect(
    observed == [0x5000, 0x1000, 0x2000, 0, 0, 0]
      && result == .success(.warnStaleData))
}

@Test func aNullRequiredPointerNeverReachesFirmware() {
  let caller = UEFIRuntimeServiceCaller(table: invocationTable())
  var calls = 0
  let result = caller.getTime(time: 0) { _, _, _, _, _, _ in
    calls += 1
    return 0
  }
  #expect(
    result == .failure(.nullRequiredPointer(service: .getTime, argument: 1)) && calls == 0)
}

@Test func anAbsentOptionalCapsuleServiceIsExactEvidenceBeforeInvocation() {
  let caller = UEFIRuntimeServiceCaller(table: invocationTable(absent: .updateCapsule))
  var calls = 0
  let result = caller.updateCapsule(
    capsuleHeaderArray: 0x3000, capsuleCount: 1, scatterGatherList: 0
  ) { _, _, _, _, _, _ in
    calls += 1
    return 0
  }
  #expect(result == .failure(.absentService(.updateCapsule)) && calls == 0)
}

@Test func virtualModeServicesAreForbiddenEvenWhenFirmwarePublishedThem() {
  let caller = UEFIRuntimeServiceCaller(table: invocationTable())
  var calls = 0
  let result = caller.setVirtualAddressMap(
    memoryMapSize: 1, descriptorSize: 48, descriptorVersion: 1, virtualMap: 0x4000
  ) { _, _, _, _, _, _ in
    calls += 1
    return 0
  }
  #expect(result == .failure(.forbiddenService(.setVirtualAddressMap)) && calls == 0)
}

@Test func variableInvocationPassesAllFiveLogicalArgumentsInInterfaceOrder() {
  let caller = UEFIRuntimeServiceCaller(table: invocationTable())
  var observed: [UInt64] = []
  let result = caller.getVariable(
    name: 0x1000, vendor: 0x1100, attributes: 0x1200, dataSize: 0x1300, data: 0x1400
  ) { entry, arg0, arg1, arg2, arg3, arg4 in
    observed = [entry, arg0, arg1, arg2, arg3, arg4]
    return UEFIStatus.bufferTooSmall.rawValue
  }
  #expect(
    observed == [0x5000 + 6 * 16, 0x1000, 0x1100, 0x1200, 0x1300, 0x1400]
      && result == .success(.bufferTooSmall))
}

@Test func resetPassesItsMachineTransitionEvidenceAndReturnsFirmwareRefusal() {
  let caller = UEFIRuntimeServiceCaller(table: invocationTable())
  var observed: [UInt64] = []
  let result = caller.resetSystem(
    type: .platformSpecific, status: .deviceError, dataSize: 7, data: 0x1800
  ) { entry, arg0, arg1, arg2, arg3, arg4 in
    observed = [entry, arg0, arg1, arg2, arg3, arg4]
    return UEFIStatus.unsupported.rawValue
  }
  #expect(
    observed == [
      0x5000 + 10 * 16, UEFIFirmwareResetType.platformSpecific.rawValue,
      UEFIStatus.deviceError.rawValue, 7, 0x1800, 0,
    ] && result == .success(.unsupported))
}

@Test func nonemptyDataWithoutStorageNeverReachesFirmware() {
  let caller = UEFIRuntimeServiceCaller(table: invocationTable())
  var calls = 0
  let result = caller.setVariable(
    name: 0x1000, vendor: 0x1100, attributes: 7, dataSize: 4, data: 0
  ) { _, _, _, _, _, _ in
    calls += 1
    return 0
  }
  #expect(
    result == .failure(.dataWithoutStorage(service: .setVariable, argument: 5, bytes: 4))
      && calls == 0)
}

@Test func anInterruptedTimeServiceCannotBeReenteredButIsReleasedOnReturn() {
  let caller = UEFIRuntimeServiceCaller(table: invocationTable())
  var inner: Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure>?
  let outer = caller.getTime(time: 0x1000) { _, _, _, _, _, _ in
    inner = caller.getTime(time: 0x1000, invoke: zeroInvoker)
    return 0
  }
  let after = caller.getTime(time: 0x1000, invoke: zeroInvoker)
  #expect(
    inner
      == .failure(.runtimeServiceBusy(requested: .getTime, active: .getTime))
      && outer == .success(.success) && after == .success(.success))
}

@Test func differentTimeServicesMayOverlapExactlyAsTheReentryTablePermits() {
  let caller = UEFIRuntimeServiceCaller(table: invocationTable())
  var wakeup: Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure>?
  let time = caller.getTime(time: 0x1000) { _, _, _, _, _, _ in
    wakeup = caller.getWakeupTime(
      enabled: 0x2000, pending: 0x2100, time: 0x2200, invoke: zeroInvoker)
    return 0
  }
  #expect(time == .success(.success) && wakeup == .success(.success))
}

@Test func independentServiceGroupsOverlapOnlyUntilTheirOwnGroupConflicts() {
  let caller = UEFIRuntimeServiceCaller(table: invocationTable())
  var variableResult: Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure>?
  var conflictingVariable: Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure>?
  let timeResult = caller.getTime(time: 0x1000) { _, _, _, _, _, _ in
    variableResult = caller.getVariable(
      name: 0x1000, vendor: 0x1100, attributes: 0, dataSize: 0x1300, data: 0
    ) { _, _, _, _, _, _ in
      conflictingVariable = caller.queryVariableInfo(
        attributes: 7,
        maximumVariableStorageSize: 0x2000,
        remainingVariableStorageSize: 0x2100,
        maximumVariableSize: 0x2200,
        invoke: zeroInvoker)
      return 0
    }
    return 0
  }
  #expect(
    timeResult == .success(.success) && variableResult == .success(.success)
      && conflictingVariable
        == .failure(.runtimeServiceBusy(requested: .queryVariableInfo, active: .getVariable)))
}

@Test func resetCannotEnterWhileAVariableWriteIsBusy() {
  let caller = UEFIRuntimeServiceCaller(table: invocationTable())
  var reset: Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure>?
  let write = caller.setVariable(
    name: 0x1000, vendor: 0x1100, attributes: 7, dataSize: 1, data: 0x1400
  ) { _, _, _, _, _, _ in
    reset = caller.resetSystem(
      type: .cold, status: .success, dataSize: 0, data: 0, invoke: zeroInvoker)
    return 0
  }
  #expect(
    write == .success(.success)
      && reset == .failure(.runtimeServiceBusy(requested: .resetSystem, active: .setVariable)))
}
