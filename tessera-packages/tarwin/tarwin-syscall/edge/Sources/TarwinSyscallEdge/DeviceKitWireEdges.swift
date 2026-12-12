import TarwinSyscallExact

/// Exact wire edges of the train-private DeviceKit and GPU driver calls.
/// These validators cover only scalar meanings, fixed geometries and user
/// span shapes carried by the call itself. Object type and rights, slot
/// lease ownership, device removal, aperture bounds, registry capacity,
/// interrupt-controller capacity, DMA pinning, firmware service contracts
/// and platform support remain implementation evidence.

public enum DeviceConfigWireIssue: Equatable, Sendable {
  case unknownWidth(UInt64)
  case offsetOutsideConfigurationSpace(UInt64)
  case misalignedOffset(offset: UInt64, width: UInt64)
  case valueExceedsWidth(value: UInt64, width: UInt64)
}

public enum DeviceConfigWireAssessment: Equatable, Sendable {
  case valid(offset: UInt32, width: UInt32, value: UInt32?)
  case refused(DeviceConfigWireIssue)
}

private func assessDeviceConfigAccessWire(
  offset: UInt64, width: UInt64
) -> DeviceConfigWireAssessment {
  guard width == 1 || width == 2 || width == 4 else {
    return .refused(.unknownWidth(width))
  }
  guard offset < 4096 else { return .refused(.offsetOutsideConfigurationSpace(offset)) }
  guard offset % width == 0 else {
    return .refused(.misalignedOffset(offset: offset, width: width))
  }
  return .valid(offset: UInt32(offset), width: UInt32(width), value: nil)
}

/// DeviceSlot.configRead carries a byte offset in the 4 KiB function
/// configuration space and a naturally aligned width of one, two or four
/// bytes. Which register exists or may be read is device evidence.
public func assessDeviceConfigReadWire(
  offset: UInt64, width: UInt64
) -> DeviceConfigWireAssessment {
  assessDeviceConfigAccessWire(offset: offset, width: width)
}

/// DeviceSlot.configWrite adds a value that must fit the access width it
/// names. The writable-bit classification and the standard-header denial
/// are kernel policy evidence beneath this wire shape.
public func assessDeviceConfigWriteWire(
  offset: UInt64, width: UInt64, value: UInt64
) -> DeviceConfigWireAssessment {
  switch assessDeviceConfigAccessWire(offset: offset, width: width) {
  case .refused(let issue): return .refused(issue)
  case .valid(let offset32, let width32, _):
    let mask: UInt64 = width == 1 ? 0xff : width == 2 ? 0xffff : 0xffff_ffff
    guard value <= mask else {
      return .refused(.valueExceedsWidth(value: value, width: width))
    }
    return .valid(offset: offset32, width: width32, value: UInt32(value))
  }
}

public enum DeviceClosedScalarWireAssessment: Equatable, Sendable {
  case valid(UInt64)
  case unknownValue(UInt64)
}

/// DeviceSlot.setPowerState carries state zero through four (D0 through
/// D3cold). Whether the function implements the target state is hardware
/// evidence.
public func assessDevicePowerStateWire(_ state: UInt64) -> DeviceClosedScalarWireAssessment {
  state <= 4 ? .valid(state) : .unknownValue(state)
}

/// DeviceSlot.reset carries kind one through three (function, bus and
/// platform reset). Availability and transition ordering are hardware and
/// lease evidence.
public func assessDeviceResetKindWire(_ kind: UInt64) -> DeviceClosedScalarWireAssessment {
  kind >= 1 && kind <= 3 ? .valid(kind) : .unknownValue(kind)
}

/// A register carrying a boolean in the device driver ABI has exactly the
/// spellings zero and one. This is shared by completion-thread registration
/// and device-memory writability.
public func assessDeviceBooleanWire(_ word: UInt64) -> DeviceClosedScalarWireAssessment {
  word <= 1 ? .valid(word) : .unknownValue(word)
}

public enum DeviceHandleListWireKind: Equatable, Sendable {
  case mmioRanges
  case wiredInterrupts

  /// The wire contract's independent entry ceilings: sixteen apertures in
  /// one device node and 2,048 interrupt objects in one inventory call.
  public var maximumEntries: UInt64 {
    switch self {
    case .mmioRanges: 16
    case .wiredInterrupts: 2048
    }
  }
}

public enum DeviceHandleListWireIssue: Equatable, Sendable {
  case tooManyEntries(UInt64)
  case zeroCapacityRequiresZeroOutput
  case missingOutput
  case invalidOutputSpan(UserSpanRefusal)
}

public enum DeviceHandleListWireAssessment: Equatable, Sendable {
  /// A zero-capacity query performs no output access and answers the total.
  case countQuery
  /// A nonempty output array of whole eight-byte handle words.
  case valid(byteCount: UInt64)
  case refused(DeviceHandleListWireIssue)
}

/// DeviceSlot.mmioRanges and DeviceSlot.interrupts use the same output
/// shape: capacity is an entry count rather than a byte count, zero capacity
/// with a zero output address is the count query, and a nonzero capacity is
/// the extent of the caller-declared eight-byte handle array.
public func assessDeviceHandleListWire(
  _ kind: DeviceHandleListWireKind, output: UInt64, capacity: UInt64,
  userRange: Range<UInt64>
) -> DeviceHandleListWireAssessment {
  guard capacity <= kind.maximumEntries else { return .refused(.tooManyEntries(capacity)) }
  if capacity == 0 {
    return output == 0 ? .countQuery : .refused(.zeroCapacityRequiresZeroOutput)
  }
  guard output != 0 else { return .refused(.missingOutput) }
  let byteCount = capacity * 8
  switch assessUserByteSpan(
    address: output, byteCount: byteCount, userRange: userRange, alignment: 8)
  {
  case .valid:
    return .valid(byteCount: byteCount)
  case .zeroLengthNoAccess:
    return .refused(.invalidOutputSpan(.emptyUserRange))
  case .refused(let refusal):
    return .refused(.invalidOutputSpan(refusal))
  }
}

public enum DeviceVectorAllocationWireIssue: Equatable, Sendable {
  case zeroCount
  case tooManyEntries(UInt64)
  case capacityBelowCount(count: UInt64, capacity: UInt64)
  case missingOutput
  case invalidOutputSpan(UserSpanRefusal)
}

public enum DeviceVectorAllocationWireAssessment: Equatable, Sendable {
  case valid(count: UInt64, byteCount: UInt64)
  case refused(DeviceVectorAllocationWireIssue)
}

/// DeviceSlot.allocateVectors requests a nonzero number of interrupt
/// vectors, bounded by the same 2,048-entry wire ceiling, and requires the
/// declared output array to have at least that many entries. The smaller
/// scratch capacity of one kernel composition is an OutOfMemory outcome,
/// not malformed input.
public func assessDeviceVectorAllocationWire(
  count: UInt64, output: UInt64, capacity: UInt64, userRange: Range<UInt64>
) -> DeviceVectorAllocationWireAssessment {
  let maximum = DeviceHandleListWireKind.wiredInterrupts.maximumEntries
  guard count != 0 else { return .refused(.zeroCount) }
  guard count <= maximum else { return .refused(.tooManyEntries(count)) }
  guard capacity <= maximum else { return .refused(.tooManyEntries(capacity)) }
  guard capacity >= count else {
    return .refused(.capacityBelowCount(count: count, capacity: capacity))
  }
  guard output != 0 else { return .refused(.missingOutput) }
  let byteCount = capacity * 8
  switch assessUserByteSpan(
    address: output, byteCount: byteCount, userRange: userRange, alignment: 8)
  {
  case .valid:
    return .valid(count: count, byteCount: byteCount)
  case .zeroLengthNoAccess:
    return .refused(.invalidOutputSpan(.emptyUserRange))
  case .refused(let refusal):
    return .refused(.invalidOutputSpan(refusal))
  }
}

public enum DeviceFirmwareWireIssue: Equatable, Sendable {
  case serviceOutOfRange(UInt64)
  case tooManyInputWords(UInt64)
  case tooManyOutputWords(UInt64)
  case zeroCountRequiresZeroInput
  case zeroCountRequiresZeroOutput
  case missingInput
  case missingOutput
  case invalidInputSpan(UserSpanRefusal)
  case invalidOutputSpan(UserSpanRefusal)
}

public enum DeviceFirmwareWireAssessment: Equatable, Sendable {
  case valid(inputWords: UInt64, outputWords: UInt64)
  case refused(DeviceFirmwareWireIssue)
}

private func assessDeviceFirmwareArrayWire(
  address: UInt64, count: UInt64, input: Bool, userRange: Range<UInt64>
) -> DeviceFirmwareWireIssue? {
  if count == 0 {
    if address != 0 {
      return input ? .zeroCountRequiresZeroInput : .zeroCountRequiresZeroOutput
    }
    return nil
  }
  guard address != 0 else { return input ? .missingInput : .missingOutput }
  switch assessUserByteSpan(
    address: address, byteCount: count * 8, userRange: userRange, alignment: 8)
  {
  case .valid:
    return nil
  case .zeroLengthNoAccess:
    return input ? .invalidInputSpan(.emptyUserRange) : .invalidOutputSpan(.emptyUserRange)
  case .refused(let refusal):
    return input ? .invalidInputSpan(refusal) : .invalidOutputSpan(refusal)
  }
}

/// DeviceSlot.firmwareCall carries a service index below 256 and at most
/// sixteen input and output words. A zero-count direction requires a zero
/// address; every nonzero direction is a whole eight-byte word array inside
/// the caller range. Equality with the service's declared input/output
/// widths is enumeration-contract evidence and is deliberately not decided
/// here. Input and output arrays may overlap because input is copied before
/// the invocation and output is written only after it completes.
public func assessDeviceFirmwareCallWire(
  service: UInt64, input: UInt64, inputCount: UInt64,
  output: UInt64, outputCapacity: UInt64, userRange: Range<UInt64>
) -> DeviceFirmwareWireAssessment {
  guard service < 256 else { return .refused(.serviceOutOfRange(service)) }
  guard inputCount <= 16 else { return .refused(.tooManyInputWords(inputCount)) }
  guard outputCapacity <= 16 else { return .refused(.tooManyOutputWords(outputCapacity)) }
  if let issue = assessDeviceFirmwareArrayWire(
    address: input, count: inputCount, input: true, userRange: userRange)
  {
    return .refused(issue)
  }
  if let issue = assessDeviceFirmwareArrayWire(
    address: output, count: outputCapacity, input: false, userRange: userRange)
  {
    return .refused(issue)
  }
  return .valid(inputWords: inputCount, outputWords: outputCapacity)
}

public enum DeviceMmioMapWireIssue: Equatable, Sendable {
  case zeroBytes
  case unknownCacheMode(UInt64)
  case misalignedOffset(offset: UInt64, pageBytes: UInt64)
  case misalignedLength(bytes: UInt64, pageBytes: UInt64)
  case extentOverflow
}

public enum DeviceMmioMapWireAssessment: Equatable, Sendable {
  case valid(frameBuffer: Bool)
  case refused(DeviceMmioMapWireIssue)
}

/// MmioRange.map carries a nonzero whole-page relative extent and cache
/// selector zero (device registers) or one (write-combining framebuffer).
/// Aperture containment, framebuffer availability, lease ownership and the
/// machine's mapping support remain device evidence. `pageBytes` is the
/// composition's power-of-two mapping granule, not user input.
public func assessMmioRangeMapWire(
  offset: UInt64, bytes: UInt64, cache: UInt64, pageBytes: UInt64
) -> DeviceMmioMapWireAssessment {
  precondition(pageBytes != 0 && pageBytes & (pageBytes - 1) == 0)
  guard bytes != 0 else { return .refused(.zeroBytes) }
  guard cache <= 1 else { return .refused(.unknownCacheMode(cache)) }
  guard offset & (pageBytes - 1) == 0 else {
    return .refused(.misalignedOffset(offset: offset, pageBytes: pageBytes))
  }
  guard bytes & (pageBytes - 1) == 0 else {
    return .refused(.misalignedLength(bytes: bytes, pageBytes: pageBytes))
  }
  let (_, overflow) = offset.addingReportingOverflow(bytes)
  guard !overflow else { return .refused(.extentOverflow) }
  return .valid(frameBuffer: cache != 0)
}

public enum DeviceDoorbellWireAssessment: Equatable, Sendable {
  case valid
  case misalignedOffset(offset: UInt64, pageBytes: UInt64)
  case extentOverflow
}

/// MmioRange.grantDoorbell names one whole device-designated page by its
/// offset in the aperture. Whether that exact page is designated, free or
/// installable write-only is doorbell-hardware evidence. `pageBytes` is the
/// composition's mapping granule, not user input.
public func assessMmioDoorbellWire(
  offset: UInt64, pageBytes: UInt64
) -> DeviceDoorbellWireAssessment {
  precondition(pageBytes != 0 && pageBytes & (pageBytes - 1) == 0)
  guard offset & (pageBytes - 1) == 0 else {
    return .misalignedOffset(offset: offset, pageBytes: pageBytes)
  }
  let (_, overflow) = offset.addingReportingOverflow(pageBytes)
  return overflow ? .extentOverflow : .valid
}

public enum DmaBufferWireIssue: Equatable, Sendable {
  case zeroBytes
  case unknownAccess(UInt64)
}

public enum DmaBufferWireAssessment: Equatable, Sendable {
  case valid(deviceRead: Bool, deviceWrite: Bool)
  case refused(DmaBufferWireIssue)
}

/// DmaBuffer.create carries a nonzero byte count and access selector one
/// (device read), two (device write) or three (both). Alignment and Memory
/// bounds depend on the domain's translation granule and object size and
/// remain implementation evidence.
public func assessDmaBufferCreateWire(
  bytes: UInt64, access: UInt64
) -> DmaBufferWireAssessment {
  guard bytes != 0 else { return .refused(.zeroBytes) }
  switch access {
  case 1: return .valid(deviceRead: true, deviceWrite: false)
  case 2: return .valid(deviceRead: false, deviceWrite: true)
  case 3: return .valid(deviceRead: true, deviceWrite: true)
  default: return .refused(.unknownAccess(access))
  }
}

public enum DeviceRootRecordWireKind: Equatable, Sendable {
  case snapshotNode
  case changeEvent

  /// The fixed version-1 output records: sixty-four words for a node and
  /// two event words plus that node record for an addition-shaped event.
  public var byteCount: UInt64 {
    switch self {
    case .snapshotNode: 512
    case .changeEvent: 528
    }
  }
}

public enum DeviceRootRecordWireAssessment: Equatable, Sendable {
  case valid(byteCount: UInt64)
  case invalidOutputSpan(UserSpanRefusal)
}

/// DeviceRoot.snapshotNode and DeviceRoot.changeEvent write one fixed
/// eight-byte-aligned record. Revision freshness and index existence are
/// registry evidence, as is whether the current answer is a snapshot or a
/// delta.
public func assessDeviceRootRecordOutputWire(
  _ kind: DeviceRootRecordWireKind, output: UInt64, userRange: Range<UInt64>
) -> DeviceRootRecordWireAssessment {
  switch assessUserByteSpan(
    address: output, byteCount: kind.byteCount, userRange: userRange, alignment: 8)
  {
  case .valid:
    return .valid(byteCount: kind.byteCount)
  case .zeroLengthNoAccess:
    return .invalidOutputSpan(.emptyUserRange)
  case .refused(let refusal):
    return .invalidOutputSpan(refusal)
  }
}

public enum FenceCreateWireAssessment: Equatable, Sendable {
  case valid
  case misalignedWordOffset(UInt64)
}

/// Fence.create names an eight-byte-aligned offset of the Memory object
/// whose pinned word carries the fence. Bounds, memory permanence, object
/// rights and slot admission remain object and device evidence.
public func assessFenceCreateWire(offset: UInt64) -> FenceCreateWireAssessment {
  offset & 7 == 0 ? .valid : .misalignedWordOffset(offset)
}

public enum DeviceMemoryWireIssue: Equatable, Sendable {
  case zeroBytes
  case misalignedOffset(offset: UInt64, pageBytes: UInt64)
  case misalignedLength(bytes: UInt64, pageBytes: UInt64)
  case extentOverflow
}

public enum DeviceMemoryWireAssessment: Equatable, Sendable {
  case valid
  case refused(DeviceMemoryWireIssue)
}

/// MmioRange.describeMemory carries a nonzero whole-page span relative to
/// its framebuffer aperture. Whether the aperture is framebuffer memory,
/// whether the span is inside it and whether it overlaps another described
/// span remain registry and device-memory evidence. `pageBytes` is the
/// device-memory translation granule, not user input.
public func assessDeviceMemoryDescribeWire(
  offset: UInt64, bytes: UInt64, pageBytes: UInt64
) -> DeviceMemoryWireAssessment {
  precondition(pageBytes != 0 && pageBytes & (pageBytes - 1) == 0)
  guard bytes != 0 else { return .refused(.zeroBytes) }
  guard offset & (pageBytes - 1) == 0 else {
    return .refused(.misalignedOffset(offset: offset, pageBytes: pageBytes))
  }
  guard bytes & (pageBytes - 1) == 0 else {
    return .refused(.misalignedLength(bytes: bytes, pageBytes: pageBytes))
  }
  let (_, overflow) = offset.addingReportingOverflow(bytes)
  guard !overflow else { return .refused(.extentOverflow) }
  return .valid
}

public enum DeviceAddressReservationWireIssue: Equatable, Sendable {
  case zeroBytes
  case notGranuleMultiple(bytes: UInt64, granuleBytes: UInt64)
  case tooLargeForFullEntropy(bytes: UInt64)
}

public enum DeviceAddressReservationWireAssessment: Equatable, Sendable {
  case valid
  case refused(DeviceAddressReservationWireIssue)
}

/// DeviceSlot.reserveAddresses carries a nonzero multiple of the GPU
/// address-space granule small enough to leave all 2^24 Appendix A.2
/// placement positions. The fixed GPU reservation region is independently
/// spelled here rather than imported from the GPU implementation:
/// `[2^46, 2^47 - 2^36)`. Existing reservations, entropy availability,
/// process state and record capacity remain implementation evidence.
/// `granuleBytes` is the composition's power-of-two placement granule, not
/// user input.
public func assessDeviceAddressReservationWire(
  bytes: UInt64, granuleBytes: UInt64
) -> DeviceAddressReservationWireAssessment {
  precondition(granuleBytes != 0 && granuleBytes & (granuleBytes - 1) == 0)
  guard bytes != 0 else { return .refused(.zeroBytes) }
  guard bytes % granuleBytes == 0 else {
    return .refused(.notGranuleMultiple(bytes: bytes, granuleBytes: granuleBytes))
  }
  let regionBytes = ((UInt64(1) << 47) - (UInt64(1) << 36)) - (UInt64(1) << 46)
  guard bytes <= regionBytes else { return .refused(.tooLargeForFullEntropy(bytes: bytes)) }
  let positions = UInt64(1) << 24
  let widest = (regionBytes - bytes) / (positions - 1)
  guard widest >= granuleBytes else { return .refused(.tooLargeForFullEntropy(bytes: bytes)) }
  return .valid
}
