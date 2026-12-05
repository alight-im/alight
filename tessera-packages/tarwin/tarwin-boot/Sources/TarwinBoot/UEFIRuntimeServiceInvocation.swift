import KCore

/// A firmware status exactly as a 64-bit UEFI service returns it. The raw
/// word is preserved because warning and OEM values are machine evidence;
/// the named constants only make the interface-defined values convenient.
public struct UEFIStatus: Equatable, Sendable {
  public static let errorBit: UInt64 = UInt64(1) << 63

  public let rawValue: UInt64

  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  public static let success = UEFIStatus(rawValue: 0)
  public static let loadError = UEFIStatus.error(code: 1)
  public static let invalidParameter = UEFIStatus.error(code: 2)
  public static let unsupported = UEFIStatus.error(code: 3)
  public static let badBufferSize = UEFIStatus.error(code: 4)
  public static let bufferTooSmall = UEFIStatus.error(code: 5)
  public static let notReady = UEFIStatus.error(code: 6)
  public static let deviceError = UEFIStatus.error(code: 7)
  public static let writeProtected = UEFIStatus.error(code: 8)
  public static let outOfResources = UEFIStatus.error(code: 9)
  public static let volumeCorrupt = UEFIStatus.error(code: 10)
  public static let volumeFull = UEFIStatus.error(code: 11)
  public static let noMedia = UEFIStatus.error(code: 12)
  public static let mediaChanged = UEFIStatus.error(code: 13)
  public static let notFound = UEFIStatus.error(code: 14)
  public static let accessDenied = UEFIStatus.error(code: 15)
  public static let noResponse = UEFIStatus.error(code: 16)
  public static let noMapping = UEFIStatus.error(code: 17)
  public static let timeout = UEFIStatus.error(code: 18)
  public static let notStarted = UEFIStatus.error(code: 19)
  public static let alreadyStarted = UEFIStatus.error(code: 20)
  public static let aborted = UEFIStatus.error(code: 21)
  public static let icmpError = UEFIStatus.error(code: 22)
  public static let tftpError = UEFIStatus.error(code: 23)
  public static let protocolError = UEFIStatus.error(code: 24)
  public static let incompatibleVersion = UEFIStatus.error(code: 25)
  public static let securityViolation = UEFIStatus.error(code: 26)
  public static let crcError = UEFIStatus.error(code: 27)
  public static let endOfMedia = UEFIStatus.error(code: 28)
  public static let endOfFile = UEFIStatus.error(code: 31)
  public static let invalidLanguage = UEFIStatus.error(code: 32)
  public static let compartmentError = UEFIStatus.error(code: 33)
  public static let ipAddressConflict = UEFIStatus.error(code: 34)
  public static let httpError = UEFIStatus.error(code: 35)

  public static let warnUnknownGlyph = UEFIStatus(rawValue: 1)
  public static let warnDeleteFailure = UEFIStatus(rawValue: 2)
  public static let warnWriteFailure = UEFIStatus(rawValue: 3)
  public static let warnBufferTooSmall = UEFIStatus(rawValue: 4)
  public static let warnStaleData = UEFIStatus(rawValue: 5)
  public static let warnFileSystem = UEFIStatus(rawValue: 6)
  public static let warnResetRequired = UEFIStatus(rawValue: 7)

  public static func error(code: UInt64) -> UEFIStatus {
    UEFIStatus(rawValue: errorBit | code)
  }

  public var isSuccess: Bool { rawValue == 0 }
  public var isError: Bool { rawValue & Self.errorBit != 0 }
  public var isWarning: Bool { !isSuccess && !isError }

  /// The interface or OEM status number with the error bit removed. Warnings
  /// and success carry the same number here; `isError` distinguishes them.
  public var code: UInt64 {
    isError ? rawValue & ~Self.errorBit : rawValue
  }
}

/// The reset kind passed to `ResetSystem`.
public enum UEFIFirmwareResetType: UInt64, Equatable, Sendable {
  case cold = 0
  case warm = 1
  case shutdown = 2
  case platformSpecific = 3
}

/// The exact reason a runtime-service invocation never reached firmware.
/// Firmware status words are not failures of this layer: they are returned
/// as `UEFIStatus` evidence because statuses such as `bufferTooSmall` are a
/// legitimate sizing protocol of the service being called.
public enum UEFIRuntimeServiceInvocationFailure: Error, Equatable {
  /// The checksum-valid table published no entry point for this optional
  /// service. Required services cannot produce this case after admission.
  case absentService(UEFIRuntimeService)
  /// Tarwin never enters the virtual-address-map services. Runtime services
  /// are used only in their physical calling mode.
  case forbiddenService(UEFIRuntimeService)
  /// A pointer argument the service requires is zero. Arguments are numbered
  /// from one in the order the UEFI service declares them.
  case nullRequiredPointer(service: UEFIRuntimeService, argument: UInt8)
  /// A nonzero byte count was presented with no data storage behind it.
  case dataWithoutStorage(service: UEFIRuntimeService, argument: UInt8, bytes: UInt64)
  /// Capsule services require at least one capsule pointer.
  case emptyCapsuleArray(UEFIRuntimeService)
  /// Entering the requested service would violate the reentry rules while
  /// `active` has not returned. The refusal is nonblocking: spinning inside
  /// an interrupted or machine-check context could deadlock against the very
  /// firmware call it interrupted.
  case runtimeServiceBusy(requested: UEFIRuntimeService, active: UEFIRuntimeService)
}

/// The serialized caller of one admitted runtime-service table.
///
/// The architecture supplies `invoke` at every call: it receives the physical
/// entry point followed by the service's first through fifth logical argument
/// words, performs the firmware calling-convention transition and returns the
/// raw status word. This type owns no memory and performs no architecture
/// work itself. Its busy word enforces the UEFI reentry table exactly across
/// processors and interrupted calls: independent time and variable reads may
/// proceed together, conflicting groups never enter firmware, and a conflict
/// is exact nonblocking evidence rather than undefined firmware behavior.
/// `setVirtualAddressMap` and `convertPointer` remain forbidden in every
/// state because Tarwin uses physical-mode runtime services only.
///
/// One machine has one fixed caller object for its one admitted table, just
/// as it has one fixed lock for one firmware resource. The constructor is
/// composition-internal and runtime-service admission is one-shot, so a second
/// serialization domain cannot be created through the public interface.
public struct UEFIRuntimeServiceCaller: ~Copyable, @unchecked Sendable {
  public let table: UEFIRuntimeServiceTable
  private let activeServices = KernelAtomicUInt64(0)

  init(table: UEFIRuntimeServiceTable) {
    self.table = table
  }

  private static func bit(_ service: UEFIRuntimeService) -> UInt64 {
    UInt64(1) << UInt64(service.rawValue)
  }

  private static func serviceBit(_ rawValue: UInt8) -> UInt64 {
    UInt64(1) << UInt64(rawValue)
  }

  private static let variableServiceMask =
    serviceBit(6) | serviceBit(7) | serviceBit(8) | serviceBit(9)
      | serviceBit(11) | serviceBit(12) | serviceBit(13)
  private static let resetForbiddenMask =
    serviceBit(1) | serviceBit(3) | serviceBit(8) | serviceBit(9) | serviceBit(11)

  /// The bits whose activity forbids entering `service`. Every conflicting
  /// group includes the service's own bit, so a second call of the same
  /// service can never pass validation merely because the specification's
  /// table names another member first.
  private static func forbiddenMask(for service: UEFIRuntimeService) -> UInt64 {
    switch service {
    case .getTime, .setTime, .getWakeupTime, .setWakeupTime:
      return bit(service)
    case .getVariable, .getNextVariableName, .setVariable,
      .getNextHighMonotonicCount, .updateCapsule, .queryCapsuleCapabilities,
      .queryVariableInfo:
      return variableServiceMask
    case .resetSystem:
      return resetForbiddenMask
    case .setVirtualAddressMap, .convertPointer:
      return 0
    }
  }

  private static func firstService(in bits: UInt64) -> UEFIRuntimeService {
    var raw: UInt8 = 0
    while raw < 14 {
      if bits & serviceBit(raw) != 0, let service = UEFIRuntimeService(rawValue: raw) {
        return service
      }
      raw += 1
    }
    // The busy word is private and only ever receives valid service bits;
    // a nonzero conflict therefore always returns in the loop above.
    return .getTime
  }

  private borrowing func enter(
    _ service: UEFIRuntimeService
  ) -> UEFIRuntimeServiceInvocationFailure? {
    let forbidden = Self.forbiddenMask(for: service)
    let own = Self.bit(service)
    var observed = activeServices.loadAcquire()
    while true {
      let conflicts = observed & forbidden
      if conflicts != 0 {
        return .runtimeServiceBusy(
          requested: service, active: Self.firstService(in: conflicts))
      }
      let exchange = activeServices.compareExchangeAcqRel(
        expected: observed, desired: observed | own)
      if exchange.exchanged { return nil }
      observed = exchange.original
    }
  }

  private borrowing func leave(_ service: UEFIRuntimeService) {
    _ = activeServices.bitwiseAndRelease(~Self.bit(service))
  }

  /// Enter one service after mechanism validation and reentry admission.
  /// All validation happens before the busy bit is taken, so a refused call
  /// changes no serialization state and never reaches firmware.
  @_semantics("tarwin.context.any")
  private borrowing func call(
    _ service: UEFIRuntimeService,
    arg0: UInt64 = 0, arg1: UInt64 = 0, arg2: UInt64 = 0,
    arg3: UInt64 = 0, arg4: UInt64 = 0,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    if service == .setVirtualAddressMap || service == .convertPointer {
      return .failure(.forbiddenService(service))
    }
    guard let entryPoint = table.entryPoint(service) else {
      return .failure(.absentService(service))
    }
    if let failure = enter(service) { return .failure(failure) }
    let rawStatus = invoke(entryPoint, arg0, arg1, arg2, arg3, arg4)
    leave(service)
    return .success(UEFIStatus(rawValue: rawStatus))
  }

  private static func nullPointer(
    _ address: UInt64, service: UEFIRuntimeService, argument: UInt8
  ) -> UEFIRuntimeServiceInvocationFailure? {
    address == 0 ? .nullRequiredPointer(service: service, argument: argument) : nil
  }

  private static func dataWithoutStorage(
    _ data: UInt64, bytes: UInt64, service: UEFIRuntimeService, argument: UInt8
  ) -> UEFIRuntimeServiceInvocationFailure? {
    bytes != 0 && data == 0
      ? .dataWithoutStorage(service: service, argument: argument, bytes: bytes) : nil
  }

  /// Read firmware's real-time clock. `capabilities` may be zero because the
  /// interface explicitly makes that output optional.
  @_semantics("tarwin.context.any")
  public borrowing func getTime(
    time: UInt64, capabilities: UInt64 = 0,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    if let failure = Self.nullPointer(time, service: .getTime, argument: 1) {
      return .failure(failure)
    }
    return call(.getTime, arg0: time, arg1: capabilities, invoke: invoke)
  }

  /// Set firmware's real-time clock from the caller's validated `EFI_TIME`.
  @_semantics("tarwin.context.any")
  public borrowing func setTime(
    time: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    if let failure = Self.nullPointer(time, service: .setTime, argument: 1) {
      return .failure(failure)
    }
    return call(.setTime, arg0: time, invoke: invoke)
  }

  /// Read the wake alarm's enabled state, pending state and time.
  @_semantics("tarwin.context.any")
  public borrowing func getWakeupTime(
    enabled: UInt64, pending: UInt64, time: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    for (address, argument) in [(enabled, UInt8(1)), (pending, 2), (time, 3)] {
      if let failure = Self.nullPointer(address, service: .getWakeupTime, argument: argument) {
        return .failure(failure)
      }
    }
    return call(.getWakeupTime, arg0: enabled, arg1: pending, arg2: time, invoke: invoke)
  }

  /// Enable or disable the wake alarm. The time pointer is optional exactly
  /// when disabling, as the interface defines.
  @_semantics("tarwin.context.any")
  public borrowing func setWakeupTime(
    enable: Bool, time: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    if enable, let failure = Self.nullPointer(time, service: .setWakeupTime, argument: 2) {
      return .failure(failure)
    }
    return call(.setWakeupTime, arg0: enable ? 1 : 0, arg1: time, invoke: invoke)
  }

  /// Read a firmware variable. `attributes` and `data` are the interface's
  /// optional outputs; `dataSize` is required because it is both the input
  /// capacity word and the output size word.
  @_semantics("tarwin.context.any")
  public borrowing func getVariable(
    name: UInt64, vendor: UInt64, attributes: UInt64, dataSize: UInt64, data: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    for (address, argument) in [(name, UInt8(1)), (vendor, 2), (dataSize, 4)] {
      if let failure = Self.nullPointer(address, service: .getVariable, argument: argument) {
        return .failure(failure)
      }
    }
    return call(
      .getVariable, arg0: name, arg1: vendor, arg2: attributes, arg3: dataSize,
      arg4: data, invoke: invoke)
  }

  /// Advance firmware's variable enumeration in place.
  @_semantics("tarwin.context.any")
  public borrowing func getNextVariableName(
    nameSize: UInt64, name: UInt64, vendor: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    for (address, argument) in [(nameSize, UInt8(1)), (name, 2), (vendor, 3)] {
      if let failure = Self.nullPointer(
        address, service: .getNextVariableName, argument: argument)
      {
        return .failure(failure)
      }
    }
    return call(
      .getNextVariableName, arg0: nameSize, arg1: name, arg2: vendor, invoke: invoke)
  }

  /// Write or delete one firmware variable. Deletion is the interface's
  /// zero-byte write; nonzero data must have storage behind it.
  @_semantics("tarwin.context.any")
  public borrowing func setVariable(
    name: UInt64, vendor: UInt64, attributes: UInt32, dataSize: UInt64, data: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    for (address, argument) in [(name, UInt8(1)), (vendor, 2)] {
      if let failure = Self.nullPointer(address, service: .setVariable, argument: argument) {
        return .failure(failure)
      }
    }
    if let failure = Self.dataWithoutStorage(
      data, bytes: dataSize, service: .setVariable, argument: 5)
    {
      return .failure(failure)
    }
    return call(
      .setVariable, arg0: name, arg1: vendor, arg2: UInt64(attributes), arg3: dataSize,
      arg4: data, invoke: invoke)
  }

  /// Read the firmware monotonic counter's next high value.
  @_semantics("tarwin.context.any")
  public borrowing func getNextHighMonotonicCount(
    count: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    if let failure = Self.nullPointer(
      count, service: .getNextHighMonotonicCount, argument: 1)
    {
      return .failure(failure)
    }
    return call(.getNextHighMonotonicCount, arg0: count, invoke: invoke)
  }

  /// Ask firmware to reset or shut down the machine. A successful call does
  /// not return; a returned status is exact firmware refusal evidence.
  @_semantics("tarwin.context.any")
  public borrowing func resetSystem(
    type: UEFIFirmwareResetType, status: UEFIStatus, dataSize: UInt64, data: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    if let failure = Self.dataWithoutStorage(
      data, bytes: dataSize, service: .resetSystem, argument: 4)
    {
      return .failure(failure)
    }
    return call(
      .resetSystem, arg0: type.rawValue, arg1: status.rawValue, arg2: dataSize,
      arg3: data, invoke: invoke)
  }

  /// Present one nonempty capsule array to firmware.
  @_semantics("tarwin.context.any")
  public borrowing func updateCapsule(
    capsuleHeaderArray: UInt64, capsuleCount: UInt64, scatterGatherList: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    if let failure = Self.nullPointer(
      capsuleHeaderArray, service: .updateCapsule, argument: 1)
    {
      return .failure(failure)
    }
    guard capsuleCount != 0 else { return .failure(.emptyCapsuleArray(.updateCapsule)) }
    return call(
      .updateCapsule, arg0: capsuleHeaderArray, arg1: capsuleCount,
      arg2: scatterGatherList, invoke: invoke)
  }

  /// Ask firmware whether one nonempty capsule array can be accepted.
  @_semantics("tarwin.context.any")
  public borrowing func queryCapsuleCapabilities(
    capsuleHeaderArray: UInt64, capsuleCount: UInt64,
    maximumCapsuleSize: UInt64, resetType: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    for (address, argument) in [
      (capsuleHeaderArray, UInt8(1)), (maximumCapsuleSize, 3), (resetType, 4),
    ] {
      if let failure = Self.nullPointer(
        address, service: .queryCapsuleCapabilities, argument: argument)
      {
        return .failure(failure)
      }
    }
    guard capsuleCount != 0 else {
      return .failure(.emptyCapsuleArray(.queryCapsuleCapabilities))
    }
    return call(
      .queryCapsuleCapabilities, arg0: capsuleHeaderArray, arg1: capsuleCount,
      arg2: maximumCapsuleSize, arg3: resetType, invoke: invoke)
  }

  /// Query storage capacity for variables of one attribute class.
  @_semantics("tarwin.context.any")
  public borrowing func queryVariableInfo(
    attributes: UInt32, maximumVariableStorageSize: UInt64,
    remainingVariableStorageSize: UInt64, maximumVariableSize: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    for (address, argument) in [
      (maximumVariableStorageSize, UInt8(2)), (remainingVariableStorageSize, 3),
      (maximumVariableSize, 4),
    ] {
      if let failure = Self.nullPointer(address, service: .queryVariableInfo, argument: argument) {
        return .failure(failure)
      }
    }
    return call(
      .queryVariableInfo, arg0: UInt64(attributes), arg1: maximumVariableStorageSize,
      arg2: remainingVariableStorageSize, arg3: maximumVariableSize, invoke: invoke)
  }

  /// Tarwin never enters virtual-address-map mode. This explicit boundary
  /// keeps the forbidden service exact even when firmware published an entry.
  @_semantics("tarwin.context.any")
  public borrowing func setVirtualAddressMap(
    memoryMapSize: UInt64, descriptorSize: UInt64, descriptorVersion: UInt32,
    virtualMap: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    .failure(.forbiddenService(.setVirtualAddressMap))
  }

  /// Tarwin never converts pointers for a virtual-mode firmware map it never
  /// establishes.
  @_semantics("tarwin.context.any")
  public borrowing func convertPointer(
    debugDisposition: UInt64, address: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<UEFIStatus, UEFIRuntimeServiceInvocationFailure> {
    .failure(.forbiddenService(.convertPointer))
  }
}
