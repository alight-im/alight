import KCore
internal import _Volatile

/// Composition authority over the machine's one locality-zero PC Client
/// TIS/FIFO register window. The physical address is evidence for
/// architecture code's mapping; it is not a virtual address and this value
/// performs no memory access. Consuming the token when constructing a
/// register interface is what makes the transport single-owner even though
/// mapping itself is an architecture operation outside this package.
public struct TPMFIFOControlAdmission: ~Copyable {
  /// Physical base of locality zero's 4 KiB TIS/FIFO window.
  public let localityWindowAddress: UInt64
  /// Exact bytes of the locality-zero window architecture code must map.
  /// The larger five-locality PC Client aperture is ownership evidence used
  /// by admission; the transport itself consumes only locality zero.
  public let registerWindowBytes: UInt64

  init(localityWindowAddress: UInt64, registerWindowBytes: UInt64) {
    self.localityWindowAddress = localityWindowAddress
    self.registerWindowBytes = registerWindowBytes
  }
}

/// The exact reason immutable memory ownership cannot bind the PC Client
/// TIS/FIFO register aperture. Unlike firmware tables, a device register
/// aperture is expected to be a true memory-map hole: overlap with any
/// descriptor, including reserved handoff backing, would give device accesses
/// and memory ownership the same physical bytes.
public enum TPMFIFOControlOwnershipFailure: Error, Equatable {
  /// The pinned map bytes cannot contain the descriptor count the immutable
  /// handoff declared. Ownership validation never reads beyond the pin.
  case memoryMapTruncated(requiredBytes: UInt64, providedBytes: UInt64)
  /// A descriptor no longer satisfies the immutable stream's ordering,
  /// extent, kind or reserved-word rules. Because handoff admission already
  /// proved the same bytes well-formed, this is substitution evidence.
  case malformedMemoryMap(entryIndex: Int)
  /// The stream ended before every declared descriptor was accepted.
  case incompleteMemoryMap
  /// Some byte of the PC Client register aperture overlaps a memory
  /// descriptor. Device-owned bytes are a hole in this ownership protocol,
  /// never RAM, firmware memory, handoff backing or unusable memory.
  case registerApertureOverlapsMemoryMap(entryIndex: Int)
}

/// Fixed shape of the PC Client memory-mapped TIS/FIFO population Tarwin's
/// early transport supports. The PC Client interface places five adjacent
/// 4 KiB locality windows at this fixed physical aperture. Tarwin consumes
/// only locality zero, but ownership validation covers the complete
/// architectural aperture so bytes belonging to another locality cannot be
/// memory-owned behind the transport's back.
public enum TPMFIFOControlSurfaceShape {
  public static let pcClientApertureAddress: UInt64 = 0xfed4_0000
  public static let localityWindowBytes: UInt64 = 0x1000
  public static let pcClientLocalityCount: UInt64 = 5
  public static let pcClientApertureBytes: UInt64 = 0x5000
}

/// Bind the complete fixed PC Client TIS/FIFO aperture against the immutable
/// memory map. This is one allocation-free pass over exactly the admitted
/// descriptor stream. It deliberately requires a memory-map hole rather than
/// merely rejecting allocator memory because device-owned bytes are never RAM
/// or handoff backing of another ownership kind.
@_semantics("tarwin.context.any")
@unsafe func bindTPMFIFOControlOwnership(
  map: UnsafeRawBufferPointer, mapCount: UInt64
) -> Result<Void, TPMFIFOControlOwnershipFailure> {
  let (neededMapBytes, overflow) = mapCount.multipliedReportingOverflow(by: 32)
  guard !overflow, neededMapBytes <= UInt64(map.count) else {
    return .failure(
      .memoryMapTruncated(requiredBytes: neededMapBytes, providedBytes: UInt64(map.count)))
  }
  var cursor = beginMemoryMap(mapCount, available: UInt64(map.count))
  for index in 0..<Int(mapCount) {
    func word(_ offset: Int) -> UInt64 {
      UInt64(littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + offset, as: UInt64.self))
    }
    let base = word(0)
    let length = word(8)
    let flags = word(16)
    guard acceptRegion(
      &cursor, base: base, length: length, typeAndAttributes: flags, reserved: word(24))
    else { return .failure(.malformedMemoryMap(entryIndex: index)) }
    if bootOwnershipOverlap(
      TPMFIFOControlSurfaceShape.pcClientApertureAddress,
      TPMFIFOControlSurfaceShape.pcClientApertureBytes,
      base, length) != 0
    {
      return .failure(.registerApertureOverlapsMemoryMap(entryIndex: index))
    }
  }
  guard completeMemoryMap(cursor) else { return .failure(.incompleteMemoryMap) }
  return .success(())
}

/// TIS/FIFO register offsets inside one locality window. The early transport
/// uses the byte access register, the low status byte and the data FIFO; the
/// capability and identification offsets are fixed architectural evidence in
/// the same window rather than authority consumed by this package.
public enum TPMFIFOLayout {
  public static let access: UInt64 = 0x00
  public static let interruptEnable: UInt64 = 0x08
  public static let interruptVector: UInt64 = 0x0c
  public static let interruptStatus: UInt64 = 0x10
  public static let interfaceCapability: UInt64 = 0x14
  public static let status: UInt64 = 0x18
  public static let data: UInt64 = 0x24
  public static let interfaceIdentifier: UInt64 = 0x30
  public static let vendorIdentifier: UInt64 = 0xf00
}

/// Volatile memory-mapped access to one composition-admitted locality-zero
/// TIS/FIFO window.
///
/// Construction consumes the noncopyable composition token. The supplied
/// address is the caller's virtual mapping, never the physical PC Client
/// address: architecture composition must already have mapped exactly
/// `admission.localityWindowAddress` with device-memory attributes. The
/// compiler cannot prove that mapping here, but consuming the token prevents
/// a second transport owner. Commands and responses move through the FIFO
/// data register itself rather than a shared memory buffer, so there is no
/// separate DMA ordering hook; the mapping's device-memory type and the
/// platform's serialized ownership are the ordering contract. The type owns
/// neither mapping and performs no allocation, interrupt use, caching or
/// retry policy.
public struct TPMFIFOMemoryMappedRegisters: TPMFIFORegisters {
  /// Virtual base of the mapped locality-zero window.
  public let baseAddress: UInt

  /// Create access to an already mapped locality-zero window. Construction
  /// refuses null or insufficiently aligned bases and arithmetic unable to
  /// represent the last byte of the architectural window. It performs no
  /// device access.
  @unsafe public init?(
    baseAddress: UInt,
    admission: consuming TPMFIFOControlAdmission
  ) {
    guard admission.registerWindowBytes == TPMFIFOControlSurfaceShape.localityWindowBytes,
      baseAddress != 0, baseAddress & 3 == 0
    else { return nil }
    let (_, overflow) = baseAddress.addingReportingOverflow(
      UInt(TPMFIFOControlSurfaceShape.localityWindowBytes) - 1)
    guard !overflow else { return nil }
    self.baseAddress = baseAddress
  }

  private func byteRegister(_ offset: UInt64) -> VolatileMappedRegister<UInt8> {
    VolatileMappedRegister<UInt8>(unsafeBitPattern: baseAddress + UInt(offset))
  }

  private func statusRegister() -> VolatileMappedRegister<UInt32> {
    VolatileMappedRegister<UInt32>(unsafeBitPattern: baseAddress + UInt(TPMFIFOLayout.status))
  }

  @_semantics("tarwin.context.any")
  public mutating func access() -> UInt8 {
    byteRegister(TPMFIFOLayout.access).load()
  }

  @_semantics("tarwin.context.any")
  public mutating func setAccess(_ value: UInt8) {
    byteRegister(TPMFIFOLayout.access).store(value)
  }

  @_semantics("tarwin.context.any")
  public mutating func status() -> UInt32 {
    statusRegister().load()
  }

  @_semantics("tarwin.context.any")
  public mutating func setStatus(_ value: UInt8) {
    byteRegister(TPMFIFOLayout.status).store(value)
  }

  @_semantics("tarwin.context.any")
  public mutating func receive() -> UInt8 {
    byteRegister(TPMFIFOLayout.data).load()
  }

  @_semantics("tarwin.context.any")
  public mutating func send(_ value: UInt8) {
    byteRegister(TPMFIFOLayout.data).store(value)
  }
}
