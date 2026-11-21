// §35 diagnostic catalogue. Codes are binary-neutral semantic values in the
// kernel; their ASCII spelling is emitted only when a log or report serializes
// one. No allocation or table lookup is needed on a panic path.
public enum TarwinDiagnosticArea: UInt8, Sendable {
  case kernel = 75  // K
  case security = 83  // S
  case boot = 66  // B
  case device = 68  // D
  case hypervisor = 72  // H
  case panic = 80  // P
}

public enum TarwinDiagnosticResponse: Sendable {
  case buildError
  case terminateProcess
  case refuseOperation
  case jetsamProcess
  case rejectBootSet
  case fallBackToOtherSlot
  case refuseBoot
  case refuseDeviceGrant
  case restartDriver
  case reportFeatureUnavailable
  case panicKernel
}

public enum TarwinDiagnostic: Sendable {
  case kernelSleepInAnyContext
  case kernelStackDepth
  case unsafeWithoutInvariant
  case systemCallOutsideLibTessera
  case codeSignatureFailureAtPageIn
  case writableExecutableMapping
  case entitlementMissing
  case footprintLimitExceeded
  case bootSetSignatureInvalid
  case bootSetBelowAntiRollback
  case slotTriesExhausted
  case mandatoryHardwareMissing
  case deviceWithoutIommuCoverage
  case driverRestart
  case dmaFault
  case hypervisorFeatureUnavailable
  case unexpectedKernelFault
  case kernelAssertionFailed
  case kernelMemoryCorruption
  case lockOrderCycle
  case systemCriticalProcessLost
  case lockupDetected
  case uncorrectableMemoryError

  public var area: TarwinDiagnosticArea {
    switch self {
    case .kernelSleepInAnyContext, .kernelStackDepth, .unsafeWithoutInvariant:
      return .kernel
    case .systemCallOutsideLibTessera, .codeSignatureFailureAtPageIn,
      .writableExecutableMapping, .entitlementMissing, .footprintLimitExceeded:
      return .security
    case .bootSetSignatureInvalid, .bootSetBelowAntiRollback, .slotTriesExhausted,
      .mandatoryHardwareMissing:
      return .boot
    case .deviceWithoutIommuCoverage, .driverRestart, .dmaFault:
      return .device
    case .hypervisorFeatureUnavailable:
      return .hypervisor
    case .unexpectedKernelFault, .kernelAssertionFailed, .kernelMemoryCorruption,
      .lockOrderCycle, .systemCriticalProcessLost, .lockupDetected,
      .uncorrectableMemoryError:
      return .panic
    }
  }

  public var number: UInt16 {
    switch self {
    case .kernelSleepInAnyContext, .systemCallOutsideLibTessera,
      .bootSetSignatureInvalid, .deviceWithoutIommuCoverage,
      .hypervisorFeatureUnavailable, .unexpectedKernelFault:
      return 1
    case .kernelStackDepth, .codeSignatureFailureAtPageIn, .bootSetBelowAntiRollback,
      .driverRestart, .kernelAssertionFailed:
      return 2
    case .unsafeWithoutInvariant, .writableExecutableMapping, .slotTriesExhausted,
      .dmaFault, .kernelMemoryCorruption:
      return 3
    case .entitlementMissing, .mandatoryHardwareMissing, .lockOrderCycle:
      return 4
    case .systemCriticalProcessLost:
      return 5
    case .lockupDetected:
      return 6
    case .uncorrectableMemoryError:
      return 7
    case .footprintLimitExceeded:
      return 10
    }
  }

  public var response: TarwinDiagnosticResponse {
    switch self {
    case .kernelSleepInAnyContext, .kernelStackDepth, .unsafeWithoutInvariant:
      return .buildError
    case .systemCallOutsideLibTessera, .codeSignatureFailureAtPageIn:
      return .terminateProcess
    case .writableExecutableMapping, .entitlementMissing:
      return .refuseOperation
    case .footprintLimitExceeded:
      return .jetsamProcess
    case .bootSetSignatureInvalid, .bootSetBelowAntiRollback:
      return .rejectBootSet
    case .slotTriesExhausted:
      return .fallBackToOtherSlot
    case .mandatoryHardwareMissing:
      return .refuseBoot
    case .deviceWithoutIommuCoverage:
      return .refuseDeviceGrant
    case .driverRestart, .dmaFault:
      return .restartDriver
    case .hypervisorFeatureUnavailable:
      return .reportFeatureUnavailable
    case .unexpectedKernelFault, .kernelAssertionFailed, .kernelMemoryCorruption,
      .lockOrderCycle, .systemCriticalProcessLost, .lockupDetected,
      .uncorrectableMemoryError:
      return .panicKernel
    }
  }

  public var logCategory: KernelCategory {
    switch self {
    case .kernelSleepInAnyContext, .kernelStackDepth, .unsafeWithoutInvariant:
      return .panic
    case .systemCallOutsideLibTessera, .codeSignatureFailureAtPageIn,
      .writableExecutableMapping, .entitlementMissing, .footprintLimitExceeded:
      return .security
    case .bootSetSignatureInvalid, .bootSetBelowAntiRollback, .slotTriesExhausted,
      .mandatoryHardwareMissing:
      return .boot
    case .deviceWithoutIommuCoverage, .driverRestart, .dmaFault:
      return .device
    case .hypervisorFeatureUnavailable:
      return .hypervisor
    case .unexpectedKernelFault, .kernelAssertionFailed, .kernelMemoryCorruption,
      .lockOrderCycle, .systemCriticalProcessLost, .lockupDetected,
      .uncorrectableMemoryError:
      return .panic
    }
  }

  /// Byte `index` of the canonical twelve-byte `TARWIN-<AREA><NNNN>`
  /// spelling. Keeping the spelling indexed (rather than building a string)
  /// lets panic and logging paths serialize it without allocation.
  public func codeByte(_ index: UInt64) -> UInt8 {
    if index == 0 { return 84 }  // T
    if index == 1 { return 65 }  // A
    if index == 2 { return 82 }  // R
    if index == 3 { return 87 }  // W
    if index == 4 { return 73 }  // I
    if index == 5 { return 78 }  // N
    if index == 6 { return 45 }  // -
    if index == 7 { return area.rawValue }
    let n = number
    if index == 8 { return UInt8(48 + n / 1000) }
    if index == 9 { return UInt8(48 + (n / 100) % 10) }
    if index == 10 { return UInt8(48 + (n / 10) % 10) }
    if index == 11 { return UInt8(48 + n % 10) }
    return 0
  }

  public func writeCode(_ emit: (UInt8) -> Void) {
    var index: UInt64 = 0
    while index < 12 {
      emit(codeByte(index))
      index += 1
    }
  }
}

/// Parse exactly one canonical twelve-byte `TARWIN-<AREA><NNNN>` code without
/// accepting prefix matches, trailing bytes, unknown areas or numbers outside
/// the section 35 catalogue.
public func parseTarwinDiagnosticCode(
  length: UInt64, byte: (UInt64) -> UInt8
) -> TarwinDiagnostic? {
  guard length == 12 else { return nil }
  var index: UInt64 = 0
  while index < 7 {
    guard byte(index) == TarwinDiagnostic.unexpectedKernelFault.codeByte(index) else { return nil }
    index += 1
  }
  guard let area = TarwinDiagnosticArea(rawValue: byte(7)) else { return nil }
  var number: UInt16 = 0
  index = 8
  while index < 12 {
    let digit = byte(index)
    guard digit >= 48 && digit <= 57 else { return nil }
    number = number * 10 + UInt16(digit - 48)
    index += 1
  }
  return tarwinDiagnostic(area: area, number: number)
}

public func tarwinDiagnostic(
  area: TarwinDiagnosticArea, number: UInt16
) -> TarwinDiagnostic? {
  switch (area, number) {
  case (.kernel, 1): return .kernelSleepInAnyContext
  case (.kernel, 2): return .kernelStackDepth
  case (.kernel, 3): return .unsafeWithoutInvariant
  case (.security, 1): return .systemCallOutsideLibTessera
  case (.security, 2): return .codeSignatureFailureAtPageIn
  case (.security, 3): return .writableExecutableMapping
  case (.security, 4): return .entitlementMissing
  case (.security, 10): return .footprintLimitExceeded
  case (.boot, 1): return .bootSetSignatureInvalid
  case (.boot, 2): return .bootSetBelowAntiRollback
  case (.boot, 3): return .slotTriesExhausted
  case (.boot, 4): return .mandatoryHardwareMissing
  case (.device, 1): return .deviceWithoutIommuCoverage
  case (.device, 2): return .driverRestart
  case (.device, 3): return .dmaFault
  case (.hypervisor, 1): return .hypervisorFeatureUnavailable
  case (.panic, 1): return .unexpectedKernelFault
  case (.panic, 2): return .kernelAssertionFailed
  case (.panic, 3): return .kernelMemoryCorruption
  case (.panic, 4): return .lockOrderCycle
  case (.panic, 5): return .systemCriticalProcessLost
  case (.panic, 6): return .lockupDetected
  case (.panic, 7): return .uncorrectableMemoryError
  default: return nil
  }
}
