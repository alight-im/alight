import KCore
internal import _Volatile

/// Memory-mapped TPM CRB register offsets. The locality registers are
/// relative to a locality window; the control registers are relative to the
/// control area whose base firmware publishes separately.
public enum TPMCRBLayout {
  public static let localityState: UInt64 = 0x00
  public static let localityControl: UInt64 = 0x08
  public static let localityStatus: UInt64 = 0x0c
  public static let interfaceIdentifier: UInt64 = 0x30
  public static let controlExtension: UInt64 = 0x38

  public static let controlRequest: UInt64 = 0x00
  public static let controlStatus: UInt64 = 0x04
  public static let controlCancel: UInt64 = 0x08
  public static let controlStart: UInt64 = 0x0c
  public static let controlInterruptEnable: UInt64 = 0x10
  public static let controlInterruptStatus: UInt64 = 0x14
  public static let controlCommandSize: UInt64 = 0x18
  public static let controlCommandAddressLow: UInt64 = 0x1c
  public static let controlCommandAddressHigh: UInt64 = 0x20
  public static let controlResponseSize: UInt64 = 0x24
  public static let controlResponseAddress: UInt64 = 0x28
  public static let controlAreaSize: UInt64 = 0x30
}

/// CRB locality and control bits used by the early transport.
public enum TPMCRBBits {
  public static let localityRequestAccess: UInt32 = 1
  public static let localityRelinquish: UInt32 = 2
  public static let localityAssigned: UInt32 = 2
  public static let localityRegisterValid: UInt32 = 0x80

  public static let controlCommandReady: UInt32 = 1
  public static let controlGoIdle: UInt32 = 2
  public static let controlStatusError: UInt32 = 1
  public static let controlStatusIdle: UInt32 = 2
  public static let controlStartInvoke: UInt32 = 1
  public static let controlCancelInvoke: UInt32 = 1
}

/// One locality-zero CRB control surface. The platform binds these operations
/// to ordered device accesses and serializes all commands, including across
/// CPUs. Address reads combine the architectural low and high halves into one
/// value. The two ordering operations are the architecture's ordering points
/// between CPU memory accesses to the command/response windows and the device
/// register evidence around them.
public protocol TPMCRBRegisters {
  mutating func localityState() -> UInt32
  mutating func setLocalityControl(_ value: UInt32)
  mutating func controlRequest() -> UInt32
  mutating func setControlRequest(_ value: UInt32)
  mutating func controlStatus() -> UInt32
  mutating func controlCancel() -> UInt32
  mutating func setControlCancel(_ value: UInt32)
  mutating func controlStart() -> UInt32
  mutating func setControlStart(_ value: UInt32)
  mutating func commandSize() -> UInt32
  mutating func commandAddress() -> UInt64
  mutating func responseSize() -> UInt32
  mutating func responseAddress() -> UInt64
  mutating func orderCommandWrites()
  mutating func orderResponseReads()
}

/// A caller-bound CRB memory window. `physicalAddress` is the system physical
/// address the platform expects the CRB control registers to publish for
/// `buffer`; the transport validates that evidence before every command.
public struct TPMCRBMemory<B: ByteBuffer> {
  public var buffer: B
  public let physicalAddress: UInt64

  public init(buffer: B, physicalAddress: UInt64) {
    self.buffer = buffer
    self.physicalAddress = physicalAddress
  }
}

/// The exact transport evidence behind a zero-length CRB submission. Every
/// failure is terminal for the transport even when it is known to precede
/// command start: boot fails closed rather than continuing over inconsistent
/// root-of-trust evidence.
public enum TPMCRBFailure: UInt8, Equatable {
  case localityNotGranted = 0
  case commandReadyTimeout = 1
  case commandWindowMismatch = 2
  case commandWindowTooSmall = 3
  case responseWindowMismatch = 4
  case responseWindowTooSmall = 5
  case overlappingWindowsDiffer = 6
  case deviceBusy = 7
  case cancelDidNotClear = 8
  case completionTimeout = 9
  case deviceError = 10
  case malformedResponse = 11
  case localityReleaseTimeout = 12
}

private func crbExtentOverlaps(_ a: UInt64, _ aLength: UInt64, _ b: UInt64, _ bLength: UInt64)
  -> Bool
{
  return a < b + bLength && b < a + aLength
}

/// Early kernel TPM CRB transport; no EFI services, interrupts, locality
/// seizure, response retry or dynamic storage. The command/response windows
/// are the device-published buffers, copied byte by byte through their ordered
/// `ByteBuffer` boundary. Exactly one start write is made for a submission. A
/// transport failure is terminal: even a lost completion after start may mean
/// the PCR was extended.
public struct TPMCRB<R: TPMCRBRegisters, C: ByteBuffer, P: ByteBuffer>: TpmPort {
  private var io: R
  private var commandMemory: TPMCRBMemory<C>
  private var responseMemory: TPMCRBMemory<P>
  private let bytes: UnsafeMutableRawBufferPointer
  private let polls: Int
  public private(set) var stopped = false
  public private(set) var failure: TPMCRBFailure?

  /// The caller owns the register interface, both device windows and the
  /// disjoint command scratch until the last transaction. The poll limit is
  /// the total bounded register-polling budget of one command, including its
  /// locality release.
  @unsafe public init?(
    registers: R,
    command: TPMCRBMemory<C>,
    response: TPMCRBMemory<P>,
    scratch: UnsafeMutableRawBufferPointer,
    pollLimit: Int
  ) {
    guard (10...4096).contains(scratch.count), pollLimit > 0,
      command.buffer.byteCount() >= 10, response.buffer.byteCount() >= 10,
      validExtent(command.physicalAddress, length: command.buffer.byteCount()),
      validExtent(response.physicalAddress, length: response.buffer.byteCount())
    else { return nil }
    self.io = registers
    commandMemory = command
    responseMemory = response
    self.bytes = scratch
    polls = pollLimit
  }

  @_semantics("tarwin.context.any")
  public func byteCount() -> UInt64 { UInt64(bytes.count) }
  @_semantics("tarwin.context.any")
  public func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  @_semantics("tarwin.context.any")
  public mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }

  private func declaredLength() -> Int {
    (Int(bytes[2]) << 24) | (Int(bytes[3]) << 16) | (Int(bytes[4]) << 8) | Int(bytes[5])
  }

  private mutating func waitLocality(assigned: Bool, left: inout Int) -> Bool {
    let wanted = assigned
      ? TPMCRBBits.localityAssigned | TPMCRBBits.localityRegisterValid
      : TPMCRBBits.localityRegisterValid
    while left > 0 {
      left -= 1
      let state = io.localityState()
      if state == .max { return false }
      if state & (TPMCRBBits.localityAssigned | TPMCRBBits.localityRegisterValid) == wanted {
        return true
      }
    }
    return false
  }

  private mutating func waitRequestClear(_ bit: UInt32, left: inout Int) -> Bool {
    while left > 0 {
      left -= 1
      let request = io.controlRequest()
      if request == .max { return false }
      if request & bit == 0 { return true }
    }
    return false
  }

  private mutating func waitStartClear(left: inout Int) -> Bool {
    while left > 0 {
      left -= 1
      let start = io.controlStart()
      if start == .max { return false }
      if start & TPMCRBBits.controlStartInvoke == 0 { return true }
    }
    return false
  }

  private mutating func releaseLocality(left: inout Int) -> Bool {
    io.setLocalityControl(TPMCRBBits.localityRelinquish)
    return waitLocality(assigned: false, left: &left)
  }

  private mutating func fail(
    _ failure: TPMCRBFailure, acquired: Bool, left: inout Int
  ) -> UInt64 {
    self.failure = failure
    if acquired { _ = releaseLocality(left: &left) }
    return 0
  }

  private mutating func validateWindows(
    commandCapacity: inout UInt64, responseCapacity: inout UInt64
  ) -> TPMCRBFailure? {
    let commandSize = UInt64(io.commandSize())
    let responseSize = UInt64(io.responseSize())
    let commandAddress = io.commandAddress()
    let responseAddress = io.responseAddress()
    guard validExtent(commandAddress, length: commandSize), commandSize >= 10
    else { return .commandWindowMismatch }
    guard validExtent(responseAddress, length: responseSize), responseSize >= 10
    else { return .responseWindowMismatch }
    guard commandAddress == commandMemory.physicalAddress else { return .commandWindowMismatch }
    guard commandSize <= commandMemory.buffer.byteCount() else { return .commandWindowTooSmall }
    guard responseAddress == responseMemory.physicalAddress else {
      return .responseWindowMismatch
    }
    guard responseSize <= responseMemory.buffer.byteCount() else {
      return .responseWindowTooSmall
    }
    if crbExtentOverlaps(commandAddress, commandSize, responseAddress, responseSize)
      && (commandAddress != responseAddress || commandSize != responseSize)
    {
      return .overlappingWindowsDiffer
    }
    commandCapacity = commandSize
    responseCapacity = responseSize
    return nil
  }

  public mutating func submit(_ commandSize: UInt64) -> UInt64 {
    guard !stopped, commandSize >= 10, commandSize <= byteCount() else { return 0 }
    let length = Int(commandSize)
    guard declaredLength() == length else { return 0 }
    stopped = true
    var left = polls

    io.setLocalityControl(TPMCRBBits.localityRequestAccess)
    guard waitLocality(assigned: true, left: &left) else {
      return fail(.localityNotGranted, acquired: false, left: &left)
    }

    io.setControlRequest(TPMCRBBits.controlCommandReady)
    guard waitRequestClear(TPMCRBBits.controlCommandReady, left: &left) else {
      return fail(.commandReadyTimeout, acquired: true, left: &left)
    }
    if io.controlStatus() & TPMCRBBits.controlStatusError != 0 {
      return fail(.deviceError, acquired: true, left: &left)
    }
    var commandCapacity: UInt64 = 0
    var responseCapacity: UInt64 = 0
    if let badWindow = validateWindows(
      commandCapacity: &commandCapacity, responseCapacity: &responseCapacity)
    {
      return fail(badWindow, acquired: true, left: &left)
    }
    guard commandSize <= commandCapacity else {
      return fail(.commandWindowTooSmall, acquired: true, left: &left)
    }
    guard io.controlStart() & TPMCRBBits.controlStartInvoke == 0 else {
      return fail(.deviceBusy, acquired: true, left: &left)
    }
    io.setControlCancel(0)
    guard io.controlCancel() & TPMCRBBits.controlCancelInvoke == 0 else {
      return fail(.cancelDidNotClear, acquired: true, left: &left)
    }

    for i in 0..<length {
      commandMemory.buffer.putByte(UInt64(i), value: bytes[i])
    }
    io.orderCommandWrites()
    io.setControlStart(TPMCRBBits.controlStartInvoke)

    guard waitStartClear(left: &left) else {
      return fail(.completionTimeout, acquired: true, left: &left)
    }
    guard io.controlStatus() & TPMCRBBits.controlStatusError == 0 else {
      return fail(.deviceError, acquired: true, left: &left)
    }
    io.orderResponseReads()

    let responseLimit = min(responseCapacity, byteCount())
    for i in 0..<10 {
      bytes[i] = responseMemory.buffer.byteAt(UInt64(i))
    }
    let expected = declaredLength()
    guard expected >= 10, UInt64(expected) <= responseLimit,
      expected <= responseMemory.buffer.byteCount()
    else {
      return fail(.malformedResponse, acquired: true, left: &left)
    }
    if expected > 10 {
      for i in 10..<expected {
        bytes[i] = responseMemory.buffer.byteAt(UInt64(i))
      }
    }

    guard releaseLocality(left: &left) else {
      failure = .localityReleaseTimeout
      return 0
    }
    stopped = false
    return UInt64(expected)
  }
}

/// Architecture ordering evidence for a memory-mapped CRB aperture.
///
/// CRB command and response memory are shared with a device. Volatile access
/// prevents the compiler from deleting the register or byte accesses, but it
/// is not by itself the platform's DMA/device ordering rule. Architecture
/// code supplies the ordering primitive for its memory model: an aarch64
/// implementation issues the required device-memory barrier, while an x64
/// implementation may use the architecture's architectural store/load fence
/// or a compiler-level fence when the memory type already provides the
/// required device ordering. Implementations must not allocate, sleep or use
/// interrupts.
public protocol TPMCRBMemoryOrdering {
  /// Order all command-window byte writes before the CRB start register write.
  @_semantics("tarwin.context.any")
  mutating func orderCommandWrites()
  /// Order completion evidence before response-window byte reads.
  @_semantics("tarwin.context.any")
  mutating func orderResponseReads()
}

/// Volatile memory-mapped access to one composition-admitted contiguous CRB
/// locality-zero/control aperture.
///
/// Construction consumes the noncopyable composition token. The two supplied
/// addresses are caller virtual mappings, never physical ACPI addresses:
/// architecture composition must already have mapped exactly
/// `admission.localityWindowAddress` and `admission.controlAreaAddress` with
/// device-memory attributes. The compiler cannot prove that mapping here,
/// but consuming the token prevents a second transport owner. The type owns
/// neither mapping and performs no allocation, interrupt use, caching or
/// retry policy.
public struct TPMCRBMemoryMappedRegisters<O: TPMCRBMemoryOrdering>: TPMCRBRegisters {
  /// Virtual base of the mapped locality-zero window.
  public let localityBaseAddress: UInt
  /// Virtual base of the mapped ACPI-published control area.
  public let controlBaseAddress: UInt
  private var ordering: O

  /// Create access to already mapped aperture addresses. Construction
  /// refuses null or unaligned bases and arithmetic unable to represent the
  /// last architectural register. It performs no device access.
  @unsafe public init?(
    localityBaseAddress: UInt,
    controlBaseAddress: UInt,
    admission: consuming TPMCRBControlAdmission,
    ordering: O
  ) {
    guard admission.registerWindowBytes == TPMCRBControlSurfaceShape.registerWindowBytes,
      localityBaseAddress != 0, controlBaseAddress != 0,
      localityBaseAddress & 3 == 0, controlBaseAddress & 7 == 0
    else { return nil }
    let (_, localityOverflow) = localityBaseAddress.addingReportingOverflow(
      UInt(TPMCRBLayout.controlExtension) + 4)
    let (_, controlOverflow) = controlBaseAddress.addingReportingOverflow(
      UInt(TPMCRBLayout.controlAreaSize) - 1)
    guard !localityOverflow, !controlOverflow else { return nil }
    self.localityBaseAddress = localityBaseAddress
    self.controlBaseAddress = controlBaseAddress
    self.ordering = ordering
  }

  private func localityRegister(_ offset: UInt64) -> VolatileMappedRegister<UInt32> {
    VolatileMappedRegister<UInt32>(unsafeBitPattern: localityBaseAddress + UInt(offset))
  }

  private func controlRegister(_ offset: UInt64) -> VolatileMappedRegister<UInt32> {
    VolatileMappedRegister<UInt32>(unsafeBitPattern: controlBaseAddress + UInt(offset))
  }

  private func controlRegister64(_ offset: UInt64) -> VolatileMappedRegister<UInt64> {
    VolatileMappedRegister<UInt64>(unsafeBitPattern: controlBaseAddress + UInt(offset))
  }

  @_semantics("tarwin.context.any")
  public mutating func localityState() -> UInt32 {
    localityRegister(TPMCRBLayout.localityState).load()
  }

  @_semantics("tarwin.context.any")
  public mutating func setLocalityControl(_ value: UInt32) {
    localityRegister(TPMCRBLayout.localityControl).store(value)
  }

  @_semantics("tarwin.context.any")
  public mutating func controlRequest() -> UInt32 {
    controlRegister(TPMCRBLayout.controlRequest).load()
  }

  @_semantics("tarwin.context.any")
  public mutating func setControlRequest(_ value: UInt32) {
    controlRegister(TPMCRBLayout.controlRequest).store(value)
  }

  @_semantics("tarwin.context.any")
  public mutating func controlStatus() -> UInt32 {
    controlRegister(TPMCRBLayout.controlStatus).load()
  }

  @_semantics("tarwin.context.any")
  public mutating func controlCancel() -> UInt32 {
    controlRegister(TPMCRBLayout.controlCancel).load()
  }

  @_semantics("tarwin.context.any")
  public mutating func setControlCancel(_ value: UInt32) {
    controlRegister(TPMCRBLayout.controlCancel).store(value)
  }

  @_semantics("tarwin.context.any")
  public mutating func controlStart() -> UInt32 {
    controlRegister(TPMCRBLayout.controlStart).load()
  }

  @_semantics("tarwin.context.any")
  public mutating func setControlStart(_ value: UInt32) {
    controlRegister(TPMCRBLayout.controlStart).store(value)
  }

  @_semantics("tarwin.context.any")
  public mutating func commandSize() -> UInt32 {
    controlRegister(TPMCRBLayout.controlCommandSize).load()
  }

  @_semantics("tarwin.context.any")
  public mutating func commandAddress() -> UInt64 {
    let low = controlRegister(TPMCRBLayout.controlCommandAddressLow).load()
    let high = controlRegister(TPMCRBLayout.controlCommandAddressHigh).load()
    return UInt64(low) | UInt64(high) << 32
  }

  @_semantics("tarwin.context.any")
  public mutating func responseSize() -> UInt32 {
    controlRegister(TPMCRBLayout.controlResponseSize).load()
  }

  @_semantics("tarwin.context.any")
  public mutating func responseAddress() -> UInt64 {
    controlRegister64(TPMCRBLayout.controlResponseAddress).load()
  }

  @_semantics("tarwin.context.any")
  public mutating func orderCommandWrites() {
    ordering.orderCommandWrites()
  }

  @_semantics("tarwin.context.any")
  public mutating func orderResponseReads() {
    ordering.orderResponseReads()
  }
}
