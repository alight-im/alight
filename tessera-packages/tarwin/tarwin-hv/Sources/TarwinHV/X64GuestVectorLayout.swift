/// CPUID-coherent standard-format XSAVE layout of the vector state a guest
/// may enable. The hypervisor contract offers only x87, SSE, AVX and the
/// three AVX-512 user components; MPX, protection keys, AMX, APX and every
/// supervisor component are outside it. Component sizes and offsets are
/// therefore machine evidence, never values inferred from a model.
///
/// The fixed prefix through the AVX upper-half component is architectural:
/// bytes zero through 575 are the legacy region and header, and component
/// two occupies bytes 576 through 831. Optional AVX-512 components begin no
/// earlier than byte 832, are 64-byte aligned and cannot overlap. A row with
/// reserved CPUID evidence set, a supervisor-component user-format bit or a
/// wrong exact size is malformed machine evidence and fails closed.
public struct X64GuestVectorLayout: Equatable, Sendable {
  /// XCR0 components this layout covers.
  public let components: UInt64
  /// End of the standard-format area for exactly those components.
  public let areaBytes: Int
  /// Standard-format offsets of the dynamic components, or zero when the
  /// component is absent. The AVX upper-half component is always at 576
  /// when present; the AVX-512 rows are CPUID evidence.
  public let upperYMMOffset: Int
  public let opmaskOffset: Int
  public let zmmHi256Offset: Int
  public let hi16ZMMOffset: Int

  private static func row(
    _ component: UInt32, size: UInt32,
    host cpuid: (UInt32, UInt32) -> X64CpuidResult
  ) -> Int? {
    let row = cpuid(0xd, component)
    guard row.eax == size, row.ebx != 0, row.edx == 0,
      row.ecx & ~UInt32(3) == 0, row.ecx & 1 == 0,
      row.ebx & 63 == 0
    else { return nil }
    return Int(row.ebx)
  }

  private static func disjoint(
    _ firstOffset: Int, _ firstBytes: Int, _ secondOffset: Int, _ secondBytes: Int
  ) -> Bool {
    firstOffset + firstBytes <= secondOffset || secondOffset + secondBytes <= firstOffset
  }

  /// Validate the CPUID leaf-D rows for `components` and compose their
  /// standard-format layout. `components` must already be a guest-control
  /// closure: x87 present, AVX implying SSE, and the three AVX-512 state
  /// components either all present or all absent with AVX enabled.
  public init?(
    components: UInt64,
    host cpuid: (UInt32, UInt32) -> X64CpuidResult
  ) {
    guard X64VectorState.minimumAreaBytes(components: components) != nil else { return nil }
    let leaf0 = cpuid(0xd, 0)
    let validComponents = UInt64(leaf0.eax) | UInt64(leaf0.edx) << 32
    guard components & ~validComponents == 0 else { return nil }

    var areaBytes = 576
    var upperYMMOffset = 0
    var opmaskOffset = 0
    var zmmHi256Offset = 0
    var hi16ZMMOffset = 0

    if components & 4 != 0 {
      guard let offset = Self.row(2, size: 256, host: cpuid), offset == 576 else { return nil }
      upperYMMOffset = offset
      areaBytes = 832
    }

    if components & 0xe0 == 0xe0 {
      guard
        let opmask = Self.row(5, size: 64, host: cpuid),
        let zmmHi256 = Self.row(6, size: 512, host: cpuid),
        let hi16ZMM = Self.row(7, size: 1024, host: cpuid),
        opmask >= 832, zmmHi256 >= 832, hi16ZMM >= 832,
        Self.disjoint(opmask, 64, zmmHi256, 512),
        Self.disjoint(opmask, 64, hi16ZMM, 1024),
        Self.disjoint(zmmHi256, 512, hi16ZMM, 1024)
      else { return nil }
      opmaskOffset = opmask
      zmmHi256Offset = zmmHi256
      hi16ZMMOffset = hi16ZMM
      areaBytes = max(areaBytes, opmask + 64)
      areaBytes = max(areaBytes, zmmHi256 + 512)
      areaBytes = max(areaBytes, hi16ZMM + 1024)
    }

    guard areaBytes <= X64VectorState.byteCount else { return nil }
    self.components = components
    self.areaBytes = areaBytes
    self.upperYMMOffset = upperYMMOffset
    self.opmaskOffset = opmaskOffset
    self.zmmHi256Offset = zmmHi256Offset
    self.hi16ZMMOffset = hi16ZMMOffset
  }

  /// Validate one complete transfer image against this exact layout.
  public func valid(_ image: UnsafeRawBufferPointer, mxcsrMask: UInt32) -> Bool {
    X64VectorState.valid(
      image, components: components, areaBytes: areaBytes, mxcsrMask: mxcsrMask)
  }

  /// Byte range of one architectural eight-byte vector lane, nil when that
  /// lane has no component in this layout.
  public func laneByteRange(register: UInt64, lane: UInt64) -> Range<Int>? {
    X64VectorState.vectorLaneByteRange(
      register: register, lane: lane, components: components,
      upperYmmOffset: upperYMMOffset, zmmHi256Offset: zmmHi256Offset,
      hi16ZmmOffset: hi16ZMMOffset)
  }
}

extension X64GuestCpuid {
  /// The exact vector-state transfer layout this guest may use on the host
  /// described by `host`, or nil when the host's CPUID leaf-D evidence is
  /// malformed. Baseline x87/SSE state is architectural even when XCR0's
  /// optional components are all withheld.
  public func vectorLayout(
    host: (UInt32, UInt32) -> X64CpuidResult
  ) -> X64GuestVectorLayout? {
    let components = extendedState(host: host) | 3
    return X64GuestVectorLayout(components: components, host: host)
  }
}
