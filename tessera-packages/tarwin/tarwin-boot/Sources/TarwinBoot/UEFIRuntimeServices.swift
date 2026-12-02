import KCore

/// The UEFI table header is the firmware interface's versioning and
/// integrity envelope: a signature, a revision, the byte count of the whole
/// table including every function pointer entry, a CRC32 over exactly those
/// bytes with the checksum field itself zeroed, and a reserved word that
/// must be zero. The kernel validates the envelope before trusting one
/// entry point in the table, because a corrupt or truncated firmware table
/// is terminal boot evidence rather than a call that might work.
public enum UEFITableLayout {
  public static let signatureOffset: UInt64 = 0
  public static let revisionOffset: UInt64 = 8
  public static let headerSizeOffset: UInt64 = 12
  public static let checksumOffset: UInt64 = 16
  public static let reservedOffset: UInt64 = 20
  public static let headerBytes: UInt64 = 24

  public static let systemTableSignature: UInt64 = 0x5453_5953_2049_4249
  public static let runtimeServicesSignature: UInt64 = 0x5652_4553_544e_5552

  /// Byte offset of the runtime services pointer inside the system table.
  /// The layout is fixed by the firmware interface: after the header come
  /// the firmware vendor pointer, the firmware revision with its padding,
  /// then the console handles and protocol pointers, and only then the
  /// runtime and boot service table pointers.
  public static let runtimeServicesPointerOffset: UInt64 = 88
  public static let bootServicesPointerOffset: UInt64 = 96
  public static let configurationCountOffset: UInt64 = 104
  public static let configurationTableOffset: UInt64 = 112
  public static let minimumSystemTableBytes: UInt64 = 120
}

/// One entry of the runtime services table in declaration order. The first
/// entry point begins immediately after the table header, one machine word
/// each. A service's presence is physical evidence: a nonzero entry point
/// the checksum-covered table carries.
public enum UEFIRuntimeService: UInt8, Sendable {
  case getTime = 0
  case setTime = 1
  case getWakeupTime = 2
  case setWakeupTime = 3
  case setVirtualAddressMap = 4
  case convertPointer = 5
  case getVariable = 6
  case getNextVariableName = 7
  case setVariable = 8
  case getNextHighMonotonicCount = 9
  case resetSystem = 10
  case updateCapsule = 11
  case queryCapsuleCapabilities = 12
  case queryVariableInfo = 13

  /// Byte offset of the service's entry point within the runtime services
  /// table.
  public var tableOffset: UInt64 {
    UEFITableLayout.headerBytes + UInt64(rawValue) * 8
  }
}

/// The number of entry points the runtime services table layout defines:
/// the fourteen services through `queryVariableInfo`.
private let serviceCount: UInt8 = 14

/// The exact reason the firmware's runtime services cannot be admitted.
/// The evidence names the table and the field: a boot that continues
/// against firmware memory it has not validated has no measured meaning,
/// so every refusal here is terminal for the runtime-services path.
public enum UEFIRuntimeServicesFailure: Error, Equatable {
  /// The caller's mapped window cannot even hold the system table header.
  case systemTableWindowTooSmall(requiredBytes: UInt64, providedBytes: UInt64)
  case invalidSystemTableSignature(UInt64)
  /// The major revision the kernel speaks is 2; anything older is a
  /// firmware interface this composition does not implement.
  case unsupportedSystemTableRevision(UInt32)
  case systemTableHeaderTooSmall(UInt32)
  case nonzeroSystemTableHeaderReserved
  case systemTableChecksumMismatch
  /// The checksum-valid header size exceeds the caller's mapped window, so
  /// part of the table was never visible to the validation.
  case systemTableTruncated(headerBytes: UInt32, windowBytes: UInt64)
  case nullRuntimeServicesPointer
  case misalignedRuntimeServicesPointer(UInt64)
  /// The runtime services pointer does not lie inside the caller's pinned
  /// window, or the window ends inside the table the header describes.
  case runtimeServicesOutsideWindow(pointer: UInt64, requiredBytes: UInt64, windowBytes: UInt64)
  /// The checksum-valid system table and runtime-services table overlap.
  /// They are separate firmware objects however well the shared bytes
  /// checksum; overlapping them would make one mutable memory extent two
  /// interface authorities.
  case overlappingRuntimeServiceTables
  case invalidRuntimeServicesSignature(UInt64)
  case runtimeServicesHeaderTooSmall(UInt32)
  case nonzeroRuntimeServicesHeaderReserved
  case runtimeServicesChecksumMismatch
  /// A service the kernel requires after the handoff carries a null entry
  /// point in a checksum-valid table.
  case absentRequiredService(UEFIRuntimeService)
}

/// The validated runtime services of one firmware boot. This is a proof
/// object: construction is the validation, the addresses are physical
/// entry points inside firmware-owned memory, and architecture code is the
/// only caller because the firmware calling convention is the
/// architecture's. `setVirtualAddressMap` and `convertPointer` are never
/// used by this composition: the kernel calls the services at their
/// physical addresses, so a boot whose firmware requires virtual-mode
/// runtime services is outside the supported population.
public struct UEFIRuntimeServiceTable: Equatable, Sendable {
  // InlineArray carries no synthesized Equatable in this toolchain, so the
  // comparison is the explicit element-wise evidence comparison.
  public static func == (a: Self, b: Self) -> Bool {
    guard a.revision == b.revision,
      a.systemTableAddress == b.systemTableAddress,
      a.systemTableBytes == b.systemTableBytes,
      a.runtimeTableAddress == b.runtimeTableAddress,
      a.runtimeTableBytes == b.runtimeTableBytes
    else { return false }
    for index in 0..<14 {
      if a.entryPoints[index] != b.entryPoints[index] { return false }
    }
    return true
  }

  /// Entry point addresses in declaration order; zero where the firmware
  /// published no entry point. Fixed inline storage because this object is
  /// built before the kernel heap exists: the table layout is part of the
  /// firmware interface and does not grow.
  public let entryPoints: InlineArray<14, UInt64>
  /// The revision word of the runtime services header.
  public let revision: UInt32
  /// The physical address and exact checksum-covered length of the system
  /// table whose immutable handoff root named this runtime table.
  public let systemTableAddress: UInt64
  public let systemTableBytes: UInt64
  /// The physical address and exact checksum-covered length of the runtime
  /// services table itself. These extents are the ownership evidence the
  /// early-boot composition binds against the immutable memory map.
  public let runtimeTableAddress: UInt64
  public let runtimeTableBytes: UInt64

  init(
    entryPoints: InlineArray<14, UInt64>, revision: UInt32,
    systemTableAddress: UInt64, systemTableBytes: UInt64,
    runtimeTableAddress: UInt64, runtimeTableBytes: UInt64
  ) {
    self.entryPoints = entryPoints
    self.revision = revision
    self.systemTableAddress = systemTableAddress
    self.systemTableBytes = systemTableBytes
    self.runtimeTableAddress = runtimeTableAddress
    self.runtimeTableBytes = runtimeTableBytes
  }


  /// The physical entry point of a service, or nil where the checksum-valid
  /// table published none. A service absent here may still be emulated by
  /// platform code; it may never be called through this table.
  public func entryPoint(_ service: UEFIRuntimeService) -> UInt64? {
    let index = Int(service.rawValue)
    guard index < entryPoints.count else { return nil }
    let address = entryPoints[index]
    return address == 0 ? nil : address
  }

  /// Whether a service is one the kernel requires after the handoff:
  /// timekeeping, the monotonic count, the variable services the boot
  /// chain's state lives behind, and reset. Capsule services are optional
  /// because a machine without capsule update still boots. A function,
  /// not a table: this composition runs before the heap exists.
  public static func required(_ service: UEFIRuntimeService) -> Bool {
    switch service {
    case .getTime, .getVariable, .getNextVariableName, .setVariable,
      .getNextHighMonotonicCount, .resetSystem, .queryVariableInfo:
      return true
    case .setTime, .getWakeupTime, .setWakeupTime, .setVirtualAddressMap,
      .convertPointer, .updateCapsule, .queryCapsuleCapabilities:
      return false
    }
  }
}

/// The reflected CRC32 of the firmware table envelope: polynomial in
/// reversed form, both input and output reflected, seeded and inverted.
/// The checksum field itself is zeroed by the caller contract: bytes at
/// `zeroingRange` contribute zero regardless of what memory holds.
func firmwareTableCRC32<S: ByteSource>(
  _ source: S, bytes: UInt64, zeroingRange: Range<UInt64>
) -> UInt32 {
  var crc: UInt32 = 0xffff_ffff
  for offset in 0..<bytes {
    let byte = zeroingRange.contains(offset) ? UInt8(0) : source.byteAt(offset)
    crc ^= UInt32(byte)
    for _ in 0..<8 {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1
    }
  }
  return ~crc
}

private func firmwareTableHeader<S: ByteSource>(
  _ source: S, at base: UInt64, windowBytes: UInt64
) -> (signature: UInt64, revision: UInt32, headerBytes: UInt32, checksum: UInt32, reserved: UInt32)? {
  // Subtraction form only: firmware-supplied addresses are adversarial and
  // an overflowing addition here would trap rather than refuse.
  guard base <= windowBytes, windowBytes - base >= UEFITableLayout.headerBytes else { return nil }
  return (
    little(source, at: base + UEFITableLayout.signatureOffset, bytes: 8),
    UInt32(truncatingIfNeeded: little(source, at: base + UEFITableLayout.revisionOffset, bytes: 4)),
    UInt32(truncatingIfNeeded: little(source, at: base + UEFITableLayout.headerSizeOffset, bytes: 4)),
    UInt32(truncatingIfNeeded: little(source, at: base + UEFITableLayout.checksumOffset, bytes: 4)),
    UInt32(truncatingIfNeeded: little(source, at: base + UEFITableLayout.reservedOffset, bytes: 4))
  )
}

/// Validate the firmware system table and the runtime services table it
/// names, in one pinned physical window. `source` is a stable mapping whose
/// byte zero is the physical base the caller chose; `systemTable` is the
/// physical address of the system table inside that window, exactly as the
/// boot information block's firmware table field published it. Validation
/// is total before any entry point is read as callable: both headers, both
/// checksums, the full extent of both tables inside the window and every
/// required entry point.
///
/// The function reads only through `source`; it never follows a firmware
/// pointer into memory the caller did not pin. The boot services pointer is
/// deliberately never read: boot services end at the handoff, and
/// validating a dead table would admit nothing.
@_semantics("tarwin.context.any")
public func admitUEFIRuntimeServices<S: ByteSource>(
  _ source: S, systemTable: UInt64
) -> Result<UEFIRuntimeServiceTable, UEFIRuntimeServicesFailure> {
  let windowBytes = source.byteCount()
  guard systemTable <= windowBytes,
    windowBytes - systemTable >= UEFITableLayout.minimumSystemTableBytes
  else {
    return .failure(.systemTableWindowTooSmall(
      requiredBytes: UEFITableLayout.minimumSystemTableBytes,
      providedBytes: systemTable <= windowBytes ? windowBytes - systemTable : 0))
  }
  guard let systemHeader = firmwareTableHeader(source, at: systemTable, windowBytes: windowBytes)
  else {
    return .failure(.systemTableWindowTooSmall(
      requiredBytes: systemTable &+ UEFITableLayout.headerBytes, providedBytes: windowBytes))
  }
  guard systemHeader.signature == UEFITableLayout.systemTableSignature else {
    return .failure(.invalidSystemTableSignature(systemHeader.signature))
  }
  guard systemHeader.revision >> 16 >= 2 else {
    return .failure(.unsupportedSystemTableRevision(systemHeader.revision))
  }
  guard UInt64(systemHeader.headerBytes) >= UEFITableLayout.minimumSystemTableBytes else {
    return .failure(.systemTableHeaderTooSmall(systemHeader.headerBytes))
  }
  guard systemHeader.reserved == 0 else {
    return .failure(.nonzeroSystemTableHeaderReserved)
  }
  guard windowBytes - systemTable >= UInt64(systemHeader.headerBytes) else {
    return .failure(.systemTableTruncated(
      headerBytes: systemHeader.headerBytes,
      windowBytes: windowBytes - systemTable))
  }
  let systemCRC = firmwareTableCRC32(
    WindowedSource(source: source, base: systemTable),
    bytes: UInt64(systemHeader.headerBytes),
    zeroingRange: UEFITableLayout.checksumOffset..<(UEFITableLayout.checksumOffset + 4))
  guard systemCRC == systemHeader.checksum else {
    return .failure(.systemTableChecksumMismatch)
  }

  let runtimePointer = little(
    source, at: systemTable + UEFITableLayout.runtimeServicesPointerOffset, bytes: 8)
  guard runtimePointer != 0 else { return .failure(.nullRuntimeServicesPointer) }
  guard alignedTo(runtimePointer, alignment: 8) else {
    return .failure(.misalignedRuntimeServicesPointer(runtimePointer))
  }
  guard runtimePointer <= windowBytes,
    windowBytes - runtimePointer >= UEFITableLayout.headerBytes
  else {
    return .failure(.runtimeServicesOutsideWindow(
      pointer: runtimePointer, requiredBytes: UEFITableLayout.headerBytes,
      windowBytes: windowBytes))
  }
  guard let runtimeHeader = firmwareTableHeader(source, at: runtimePointer, windowBytes: windowBytes)
  else {
    return .failure(.runtimeServicesOutsideWindow(
      pointer: runtimePointer, requiredBytes: UEFITableLayout.headerBytes,
      windowBytes: windowBytes))
  }
  guard runtimeHeader.signature == UEFITableLayout.runtimeServicesSignature else {
    return .failure(.invalidRuntimeServicesSignature(runtimeHeader.signature))
  }
  // The table must carry every service the interface defines through
  // queryVariableInfo; a shorter valid table is a firmware from before the
  // interface this composition speaks.
  let minimumTableBytes = UEFITableLayout.headerBytes + UInt64(serviceCount) * 8
  guard UInt64(runtimeHeader.headerBytes) >= minimumTableBytes else {
    return .failure(.runtimeServicesHeaderTooSmall(runtimeHeader.headerBytes))
  }
  guard runtimeHeader.reserved == 0 else {
    return .failure(.nonzeroRuntimeServicesHeaderReserved)
  }
  guard windowBytes - runtimePointer >= UInt64(runtimeHeader.headerBytes) else {
    return .failure(.runtimeServicesOutsideWindow(
      pointer: runtimePointer, requiredBytes: UInt64(runtimeHeader.headerBytes),
      windowBytes: windowBytes))
  }
  let runtimeCRC = firmwareTableCRC32(
    WindowedSource(source: source, base: runtimePointer),
    bytes: UInt64(runtimeHeader.headerBytes),
    zeroingRange: UEFITableLayout.checksumOffset..<(UEFITableLayout.checksumOffset + 4))
  guard runtimeCRC == runtimeHeader.checksum else {
    return .failure(.runtimeServicesChecksumMismatch)
  }
  // Both extents were proven inside the window above, so these additions
  // cannot overflow. Equality of one end and the other base is adjacency,
  // not overlap.
  let systemEnd = systemTable + UInt64(systemHeader.headerBytes)
  let runtimeEnd = runtimePointer + UInt64(runtimeHeader.headerBytes)
  guard systemEnd <= runtimePointer || runtimeEnd <= systemTable else {
    return .failure(.overlappingRuntimeServiceTables)
  }

  var entryPoints = InlineArray<14, UInt64>(repeating: 0)
  var raw: UInt8 = 0
  while raw < serviceCount {
    guard let service = UEFIRuntimeService(rawValue: raw) else { break }
    entryPoints[Int(raw)] = little(
      source, at: runtimePointer + service.tableOffset, bytes: 8)
    raw += 1
  }
  let table = UEFIRuntimeServiceTable(
    entryPoints: entryPoints, revision: runtimeHeader.revision,
    systemTableAddress: systemTable, systemTableBytes: UInt64(systemHeader.headerBytes),
    runtimeTableAddress: runtimePointer, runtimeTableBytes: UInt64(runtimeHeader.headerBytes))
  raw = 0
  while raw < serviceCount {
    guard let service = UEFIRuntimeService(rawValue: raw) else { break }
    if UEFIRuntimeServiceTable.required(service), table.entryPoint(service) == nil {
      return .failure(.absentRequiredService(service))
    }
    raw += 1
  }
  return .success(table)
}
