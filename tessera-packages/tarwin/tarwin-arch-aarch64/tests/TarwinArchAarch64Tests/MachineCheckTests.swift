import TarwinArchAarch64
import Testing

private func esr(
  _ exceptionClass: ArmExceptionClass, iss: UInt64, iss2: UInt64 = 0
) -> ArmExceptionSyndrome {
  ArmExceptionSyndrome(
    rawValue: UInt64(exceptionClass.rawValue) << 26 | (iss & 0x1ff_ffff) | iss2 << 32)
}

@Test func sErrorSyndromeDecodesEveryArchitectedAsynchronousErrorType() {
  let cases:
    [(UInt64, ArmAsynchronousErrorType)] = [
      (0, .uncontainable),
      (1, .unrecoverable),
      (2, .restartable),
      (3, .recoverable),
      (6, .corrected),
    ]
  for (aet, expected) in cases {
    let decoded = ArmSErrorSyndrome(syndrome: esr(.sError, iss: aet << 10))
    #expect(decoded != nil)
    #expect(decoded?.implementationDefined == false)
    #expect(decoded?.asynchronousErrorType == expected)
    #expect(decoded?.kind == .architected(expected))
  }
  #expect(ArmAsynchronousErrorType.corrected.isCorrected)
  #expect(!ArmAsynchronousErrorType.corrected.isUncorrected)
  #expect(ArmAsynchronousErrorType.recoverable.isUncorrected)
}

@Test func sErrorSyndromePreservesImplementationDefinedAndReservedEvidence() {
  let implementation = ArmSErrorSyndrome(syndrome: esr(.sError, iss: (1 << 24) | 0x5a5))
  #expect(implementation?.implementationDefined == true)
  #expect(implementation?.kind == .implementationDefined((1 << 24) | 0x5a5))

  for aet in [UInt64(4), 5, 7] {
    let reserved = ArmSErrorSyndrome(syndrome: esr(.sError, iss: aet << 10))
    #expect(reserved?.kind == .reserved(UInt8(aet)))
  }
}

@Test func sErrorSyndromeRefusesOtherClassesAndIncompleteEvidence() {
  #expect(ArmSErrorSyndrome(syndrome: esr(.dataAbortCurrent, iss: 0)) == nil)
  #expect(ArmSErrorSyndrome(syndrome: esr(.sError, iss: 0, iss2: 1)) == nil)
  let highBits = ArmExceptionSyndrome(
    rawValue: UInt64(ArmExceptionClass.sError.rawValue) << 26 | UInt64(1) << 56)
  #expect(ArmSErrorSyndrome(syndrome: highBits) == nil)
}

@Test func memoryErrorExceptionDecodesSynchronousExternalAbortForms() {
  let access = armMemoryErrorException(
    slot: .lowerA64Sync, syndrome: esr(.dataAbortLower, iss: 0x10))
  #expect(
    access == ArmMemoryErrorException(
      kind: .synchronousExternalAbort(
        ArmExternalMemoryAbort(
          tableWalkLevel: nil, parityOrECC: false, instructionFetch: false)),
      fromUser: true))

  let walk = armMemoryErrorException(
    slot: .currentSPxSync, syndrome: esr(.instructionAbortCurrent, iss: 0x16))
  #expect(
    walk == ArmMemoryErrorException(
      kind: .synchronousExternalAbort(
        ArmExternalMemoryAbort(
          tableWalkLevel: 2, parityOrECC: false, instructionFetch: true)),
      fromUser: false))

  let parity = armMemoryErrorException(
    slot: .currentSP0Sync, syndrome: esr(.dataAbortCurrent, iss: 0x18))
  #expect(
    parity == ArmMemoryErrorException(
      kind: .synchronousExternalAbort(
        ArmExternalMemoryAbort(
          tableWalkLevel: nil, parityOrECC: true, instructionFetch: false)),
      fromUser: false))

  let parityWalk = armMemoryErrorException(
    slot: .lowerA64Sync, syndrome: esr(.dataAbortLower, iss: 0x1e))
  #expect(
    parityWalk == ArmMemoryErrorException(
      kind: .synchronousExternalAbort(
        ArmExternalMemoryAbort(
          tableWalkLevel: 2, parityOrECC: true, instructionFetch: false)),
      fromUser: true))
}

@Test func memoryErrorExceptionDecodesSErrorAndRefusesNonErrorEvidence() {
  let corrected = armMemoryErrorException(
    slot: .lowerA64SError, syndrome: esr(.sError, iss: 6 << 10))
  #expect(
    corrected == ArmMemoryErrorException(
      kind: .sError(.architected(.corrected)), fromUser: true))

  let kernelSError = armMemoryErrorException(
    slot: .currentSPxSError, syndrome: esr(.sError, iss: 3 << 10))
  #expect(
    kernelSError == ArmMemoryErrorException(
      kind: .sError(.architected(.recoverable)), fromUser: false))

  // Ordinary memory faults are for armMemoryFault, never for the memory-error
  // path, and an abort class mismatched to its vector is malformed evidence.
  #expect(
    armMemoryErrorException(slot: .lowerA64Sync, syndrome: esr(.dataAbortLower, iss: 0x07))
      == nil)
  #expect(
    armMemoryErrorException(slot: .lowerA64Sync, syndrome: esr(.dataAbortLower, iss: 0x20))
      == nil)
  #expect(
    armMemoryErrorException(slot: .lowerA64Sync, syndrome: esr(.dataAbortCurrent, iss: 0x10))
      == nil)
  #expect(
    armMemoryErrorException(slot: .currentSPxIRQ, syndrome: esr(.sError, iss: 0)) == nil)
}

private let machineCheckCopyFaults = ArmExpectedUserCopyFaults(
  load8Access: 0x1000, load8Fixup: 0x2000,
  store8Access: 0x1010, store8Fixup: 0x2010)

private func containedUserMemoryAction() -> ArmMemoryErrorAction {
  ArmMemoryErrorAction(
    physicalPage: 0x4000, retirePage: true, terminateUserMappings: true)
}

@Test func machineCheckEventRequiresAFinishedRecordScan() {
  var event = ArmMachineCheckEvent(
    exception: ArmMemoryErrorException(
      kind: .sError(.architected(.corrected)), fromUser: true))
  #expect(event.outcome(instructionPointer: 0, copyFaults: machineCheckCopyFaults) == .panic)
  event.finishRecordScan()
  #expect(event.outcome(instructionPointer: 0, copyFaults: machineCheckCopyFaults) == .resume)
}

@Test func machineCheckEventResumesCorrectedAndContainedRestartableErrors() {
  var corrected = ArmMachineCheckEvent(
    exception: ArmMemoryErrorException(
      kind: .sError(.architected(.corrected)), fromUser: false))
  corrected.finishRecordScan()
  #expect(corrected.outcome(instructionPointer: 0, copyFaults: machineCheckCopyFaults) == .resume)

  for type in [ArmAsynchronousErrorType.restartable, .recoverable] {
    var isolated = ArmMachineCheckEvent(
      exception: ArmMemoryErrorException(
        kind: .sError(.architected(type)), fromUser: false))
    isolated.note(containedUserMemoryAction())
    isolated.finishRecordScan()
    #expect(isolated.outcome(instructionPointer: 0x1000, copyFaults: machineCheckCopyFaults) == .resume)

    var unproven = ArmMachineCheckEvent(
      exception: ArmMemoryErrorException(
        kind: .sError(.architected(type)), fromUser: false))
    unproven.finishRecordScan()
    #expect(unproven.outcome(instructionPointer: 0x1000, copyFaults: machineCheckCopyFaults) == .panic)

    var onlyCounted = ArmMachineCheckEvent(
      exception: ArmMemoryErrorException(
        kind: .sError(.architected(type)), fromUser: false))
    onlyCounted.note(
      ArmMemoryErrorAction(physicalPage: 0x4000, countCorrected: true, retirePage: true))
    onlyCounted.finishRecordScan()
    #expect(onlyCounted.outcome(instructionPointer: 0x1000, copyFaults: machineCheckCopyFaults) == .panic)
  }
}

@Test func machineCheckEventTerminatesConsumedUserExecution() {
  var event = ArmMachineCheckEvent(
    exception: ArmMemoryErrorException(
      kind: .sError(.architected(.unrecoverable)), fromUser: true))
  event.note(containedUserMemoryAction())
  event.finishRecordScan()
  #expect(
    event.outcome(instructionPointer: 0x5000, copyFaults: machineCheckCopyFaults)
      == .terminateInterruptedThread)

  var synchronous = ArmMachineCheckEvent(
    exception: ArmMemoryErrorException(
      kind: .synchronousExternalAbort(
        ArmExternalMemoryAbort(
          tableWalkLevel: nil, parityOrECC: false, instructionFetch: false)),
      fromUser: true))
  synchronous.note(containedUserMemoryAction())
  synchronous.finishRecordScan()
  #expect(
    synchronous.outcome(instructionPointer: 0x5000, copyFaults: machineCheckCopyFaults)
      == .terminateInterruptedThread)
}

@Test func machineCheckEventUsesOnlyExactSynchronousDataCopyFixups() {
  var copy = ArmMachineCheckEvent(
    exception: ArmMemoryErrorException(
      kind: .synchronousExternalAbort(
        ArmExternalMemoryAbort(
          tableWalkLevel: nil, parityOrECC: false, instructionFetch: false)),
      fromUser: false))
  copy.note(containedUserMemoryAction())
  copy.finishRecordScan()
  #expect(
    copy.outcome(instructionPointer: 0x1000, copyFaults: machineCheckCopyFaults)
      == .copyFixup(0x2000))
  #expect(copy.outcome(instructionPointer: 0x1010, copyFaults: machineCheckCopyFaults) == .copyFixup(0x2010))
  #expect(copy.outcome(instructionPointer: 0x1004, copyFaults: machineCheckCopyFaults) == .panic)

  var fetch = ArmMachineCheckEvent(
    exception: ArmMemoryErrorException(
      kind: .synchronousExternalAbort(
        ArmExternalMemoryAbort(
          tableWalkLevel: nil, parityOrECC: false, instructionFetch: true)),
      fromUser: false))
  fetch.note(containedUserMemoryAction())
  fetch.finishRecordScan()
  #expect(fetch.outcome(instructionPointer: 0x1000, copyFaults: machineCheckCopyFaults) == .panic)

  var asynchronous = ArmMachineCheckEvent(
    exception: ArmMemoryErrorException(
      kind: .sError(.architected(.unrecoverable)), fromUser: false))
  asynchronous.note(containedUserMemoryAction())
  asynchronous.finishRecordScan()
  #expect(asynchronous.outcome(instructionPointer: 0x1000, copyFaults: machineCheckCopyFaults) == .panic)
}

@Test func machineCheckEventPanicsForUncontainedOrUnknownEvidence() {
  for kind in [
    ArmSErrorKind.architected(.uncontainable),
    .implementationDefined(0x105a5),
    .reserved(4),
  ] {
    var event = ArmMachineCheckEvent(
      exception: ArmMemoryErrorException(kind: .sError(kind), fromUser: true))
    event.note(containedUserMemoryAction())
    event.finishRecordScan()
    #expect(event.outcome(instructionPointer: 0, copyFaults: machineCheckCopyFaults) == .panic)
  }

  var kernelMemory = ArmMachineCheckEvent(
    exception: ArmMemoryErrorException(
      kind: .sError(.architected(.corrected)), fromUser: false))
  kernelMemory.note(ArmMemoryErrorAction(physicalPage: 0x8000, panic: true))
  kernelMemory.finishRecordScan()
  #expect(kernelMemory.outcome(instructionPointer: 0, copyFaults: machineCheckCopyFaults) == .panic)
}
