import KCore

/// The TPM interface start methods Tarwin knows how to interpret from an
/// ACPI TPM2 table. The table names the machine's measurement-interface
/// evidence; the register or mailbox window used by a particular transport
/// remains that transport's own platform evidence.
public enum ACPITPM2StartMethod: UInt32, Equatable, Sendable {
  /// A memory-mapped TIS/FIFO interface. The TPM2 table carries no control
  /// area or method parameters for this form.
  case memoryMapped = 6
  /// Command/response buffer without a start-method write.
  case commandBuffer = 7
  /// Command/response buffer with a start-method write.
  case commandBufferWithStartMethod = 8
  /// Command/response buffer reached through the Arm SMC doorbell.
  case commandBufferWithArmSMC = 11
  /// Microsoft Pluton command-buffer interface evidence.
  case commandBufferWithPluton = 13
  /// Command/response buffer reached through Arm FF-A.
  case commandBufferWithArmFFA = 15
}

/// The complete revision-4 ACPI TPM2 table evidence interpreted for boot
/// composition. `methodParameters` are retained as table evidence even when
/// the first transport consumer does not need every byte. The event-log tail
/// is cross-checked against TBIB when nonzero; zero means the table publishes
/// no firmware log area.
public struct ACPITPM2Interface: Equatable, Sendable {
  public let platformClass: UInt16
  public let controlAddress: UInt64
  public let startMethod: ACPITPM2StartMethod
  public let methodParameters: InlineArray<12, UInt8>
  public let logMinimumLength: UInt32
  public let logAddress: UInt64

  init(
    platformClass: UInt16, controlAddress: UInt64, startMethod: ACPITPM2StartMethod,
    methodParameters: InlineArray<12, UInt8>, logMinimumLength: UInt32, logAddress: UInt64
  ) {
    self.platformClass = platformClass
    self.controlAddress = controlAddress
    self.startMethod = startMethod
    self.methodParameters = methodParameters
    self.logMinimumLength = logMinimumLength
    self.logAddress = logAddress
  }

  public static func == (
    left: borrowing ACPITPM2Interface,
    right: borrowing ACPITPM2Interface
  ) -> Bool {
    let leftCopy = copy left
    let rightCopy = copy right
    var same = leftCopy.platformClass == rightCopy.platformClass
      && leftCopy.controlAddress == rightCopy.controlAddress
      && leftCopy.startMethod == rightCopy.startMethod
      && leftCopy.logMinimumLength == rightCopy.logMinimumLength
      && leftCopy.logAddress == rightCopy.logAddress
    for index in 0..<12 {
      same = same && leftCopy.methodParameters[index] == rightCopy.methodParameters[index]
    }
    return same
  }
}

/// Exact structural evidence preventing use of ACPI TPM2 table bytes.
public enum ACPITPM2DiscoveryFailure: Error, Equatable {
  case firmware(ACPIFirmwareDiscoveryFailure)
  case duplicateTPM2(entryIndex: Int)
  case tpm2OutsideWindow(pointer: UInt64, requiredBytes: UInt64, windowBytes: UInt64)
  case tpm2Truncated(length: UInt32, availableBytes: UInt64)
  case invalidTPM2Length(UInt32)
  case unsupportedTPM2Revision(UInt8)
  case tpm2ChecksumMismatch
  case invalidPlatformClass(UInt16)
  case nonzeroReserved
  case unsupportedStartMethod(UInt32)
  case memoryMappedInterfaceHasControlArea
  case memoryMappedInterfaceHasParameters
  case invalidControlArea
  case inconsistentLogArea
}

struct ACPITPM2Location: Equatable, Sendable {
  var tpm2Address: UInt64?
  var tpm2Bytes: UInt64
  var xsdtEntryIndex: Int?
  var rsdpAddress: UInt64
  var xsdtAddress: UInt64
  var xsdtBytes: UInt64
}

struct ACPITPM2DiscoveryEvidence: Equatable, Sendable {
  var interface: ACPITPM2Interface?
  var location: ACPITPM2Location
}

private let acpiTPM2Signature: UInt32 = 0x324d_5054
private let acpiTPM2Bytes: UInt64 = 76
private let acpiTPM2ControlAreaBytes: UInt64 = 48

/// Locate ACPI's TPM2 measurement-interface table through one complete
/// checksum-valid RSDP/XSDT walk. Absence is exact negative machine evidence;
/// malformed or duplicated evidence is refusal rather than fallback. Only the
/// revision-4 table is admitted because its fixed tail carries the firmware
/// event-log area that boot composition uses as independent TBIB continuity
/// evidence.
@_semantics("tarwin.context.any")
func locateACPITPM2Interface<S: ByteSource>(
  _ source: S, rsdp: UInt64
) -> Result<ACPITPM2DiscoveryEvidence, ACPITPM2DiscoveryFailure> {
  func firmware(_ failure: ACPIFirmwareDiscoveryFailure)
    -> Result<ACPITPM2DiscoveryEvidence, ACPITPM2DiscoveryFailure>
  { .failure(.firmware(failure)) }
  let windowBytes = source.byteCount()
  guard rsdp != 0 else { return firmware(.nullRSDP) }
  guard alignedTo(rsdp, alignment: 16) else { return firmware(.misalignedRSDP(rsdp)) }
  guard acpiAvailable(source, at: rsdp, bytes: ACPIFirmwareTableLayout.rsdpBytes) else {
    return firmware(.rsdpOutsideWindow(
      pointer: rsdp, requiredBytes: ACPIFirmwareTableLayout.rsdpBytes,
      windowBytes: windowBytes))
  }
  let rsdpWindow = WindowedSource(source: source, base: rsdp)
  guard little(rsdpWindow, at: 0, bytes: 8) == ACPIFirmwareTableLayout.rsdpSignature else {
    return firmware(.invalidRSDPSignature(little(rsdpWindow, at: 0, bytes: 8)))
  }
  let revision = rsdpWindow.byteAt(15)
  guard revision == 2 else { return firmware(.unsupportedRSDPRevision(revision)) }
  guard acpiChecksumValid(rsdpWindow, bytes: 20) else {
    return firmware(.rsdpChecksumMismatch)
  }
  let rsdpLength = UInt32(truncatingIfNeeded: little(rsdpWindow, at: 20, bytes: 4))
  guard UInt64(rsdpLength) == ACPIFirmwareTableLayout.rsdpBytes else {
    return firmware(.invalidRSDPExtendedLength(rsdpLength))
  }
  guard acpiChecksumValid(rsdpWindow, bytes: ACPIFirmwareTableLayout.rsdpBytes) else {
    return firmware(.rsdpExtendedChecksumMismatch)
  }
  guard little(rsdpWindow, at: 33, bytes: 3) == 0 else {
    return firmware(.nonzeroRSDPReserved)
  }

  let xsdtPointer = little(rsdpWindow, at: 24, bytes: 8)
  guard xsdtPointer != 0 else { return firmware(.nullXSDTPointer) }
  guard acpiAvailable(source, at: xsdtPointer, bytes: ACPIFirmwareTableLayout.sdtHeaderBytes)
  else {
    return firmware(.xsdtOutsideWindow(
      pointer: xsdtPointer, requiredBytes: ACPIFirmwareTableLayout.sdtHeaderBytes,
      windowBytes: windowBytes))
  }
  let xsdt = WindowedSource(source: source, base: xsdtPointer)
  guard UInt32(truncatingIfNeeded: little(xsdt, at: 0, bytes: 4))
    == ACPIFirmwareTableLayout.xsdtSignature
  else {
    return firmware(.invalidXSDTSignature(
      UInt32(truncatingIfNeeded: little(xsdt, at: 0, bytes: 4))))
  }
  let xsdtLength = UInt32(truncatingIfNeeded: little(xsdt, at: 4, bytes: 4))
  guard UInt64(xsdtLength) >= ACPIFirmwareTableLayout.sdtHeaderBytes else {
    return firmware(.xsdtHeaderTooSmall(length: xsdtLength))
  }
  guard (UInt64(xsdtLength) - ACPIFirmwareTableLayout.sdtHeaderBytes) % 8 == 0 else {
    return firmware(.xsdtLengthNotEntryAligned(length: xsdtLength))
  }
  let availableXSDTBytes = source.byteCount() - xsdtPointer
  guard UInt64(xsdtLength) <= availableXSDTBytes else {
    return firmware(.xsdtTruncated(length: xsdtLength, availableBytes: availableXSDTBytes))
  }
  guard acpiChecksumValid(xsdt, bytes: UInt64(xsdtLength)) else {
    return firmware(.xsdtChecksumMismatch)
  }

  var tpm2Address: UInt64?
  var tpm2EntryIndex: Int?
  var position = ACPIFirmwareTableLayout.sdtHeaderBytes
  var entryIndex = 0
  while position < UInt64(xsdtLength) {
    let entry = little(xsdt, at: position, bytes: 8)
    guard entry != 0 else { return firmware(.nullXSDTEntry(index: entryIndex)) }
    guard acpiAvailable(source, at: entry, bytes: 4) else {
      return firmware(.xsdtEntryOutsideWindow(
        index: entryIndex, pointer: entry, windowBytes: windowBytes))
    }
    let child = WindowedSource(source: source, base: entry)
    if UInt32(truncatingIfNeeded: little(child, at: 0, bytes: 4)) == acpiTPM2Signature {
      guard tpm2Address == nil else { return .failure(.duplicateTPM2(entryIndex: entryIndex)) }
      tpm2Address = entry
      tpm2EntryIndex = entryIndex
    }
    position += 8
    entryIndex += 1
  }

  var interface: ACPITPM2Interface?
  var tpm2Bytes: UInt64 = 0
  if let tableAddress = tpm2Address {
    guard acpiAvailable(source, at: tableAddress, bytes: ACPIFirmwareTableLayout.sdtHeaderBytes)
    else {
      return .failure(.tpm2OutsideWindow(
        pointer: tableAddress, requiredBytes: ACPIFirmwareTableLayout.sdtHeaderBytes,
        windowBytes: windowBytes))
    }
    let table = WindowedSource(source: source, base: tableAddress)
    let length = UInt32(truncatingIfNeeded: little(table, at: 4, bytes: 4))
    guard UInt64(length) == acpiTPM2Bytes else {
      return .failure(.invalidTPM2Length(length))
    }
    let availableTableBytes = source.byteCount() - tableAddress
    guard UInt64(length) <= availableTableBytes else {
      return .failure(.tpm2Truncated(length: length, availableBytes: availableTableBytes))
    }
    guard acpiChecksumValid(table, bytes: UInt64(length)) else {
      return .failure(.tpm2ChecksumMismatch)
    }
    let tableRevision = table.byteAt(8)
    guard tableRevision == 4 else { return .failure(.unsupportedTPM2Revision(tableRevision)) }
    let platformClass = UInt16(truncatingIfNeeded: little(table, at: 36, bytes: 2))
    guard platformClass <= 1 else { return .failure(.invalidPlatformClass(platformClass)) }
    guard little(table, at: 38, bytes: 2) == 0 else { return .failure(.nonzeroReserved) }
    let controlAddress = little(table, at: 40, bytes: 8)
    let encodedMethod = UInt32(truncatingIfNeeded: little(table, at: 48, bytes: 4))
    guard let startMethod = ACPITPM2StartMethod(rawValue: encodedMethod) else {
      return .failure(.unsupportedStartMethod(encodedMethod))
    }
    var parameters = InlineArray<12, UInt8>(repeating: 0)
    var parametersZero = true
    for index in 0..<12 {
      let byte = table.byteAt(52 + UInt64(index))
      parameters[index] = byte
      if byte != 0 { parametersZero = false }
    }
    if startMethod == .memoryMapped {
      guard controlAddress == 0 else {
        return .failure(.memoryMappedInterfaceHasControlArea)
      }
      guard parametersZero else {
        return .failure(.memoryMappedInterfaceHasParameters)
      }
    }
    if controlAddress != 0 {
      guard validExtent(controlAddress, length: acpiTPM2ControlAreaBytes) else {
        return .failure(.invalidControlArea)
      }
    }
    let logMinimumLength = UInt32(truncatingIfNeeded: little(table, at: 64, bytes: 4))
    let logAddress = little(table, at: 68, bytes: 8)
    guard (logMinimumLength == 0) == (logAddress == 0),
      logAddress == 0 || validExtent(logAddress, length: UInt64(logMinimumLength))
    else { return .failure(.inconsistentLogArea) }
    interface = ACPITPM2Interface(
      platformClass: platformClass, controlAddress: controlAddress,
      startMethod: startMethod, methodParameters: parameters,
      logMinimumLength: logMinimumLength, logAddress: logAddress)
    tpm2Bytes = UInt64(length)
  }
  return .success(ACPITPM2DiscoveryEvidence(
    interface: interface,
    location: ACPITPM2Location(
      tpm2Address: tpm2Address, tpm2Bytes: tpm2Bytes, xsdtEntryIndex: tpm2EntryIndex,
      rsdpAddress: rsdp, xsdtAddress: xsdtPointer, xsdtBytes: UInt64(xsdtLength))))
}

/// Exact memory-ownership evidence for the consumed ACPI TPM2 root chain.
public enum ACPITPM2OwnershipFailure: Error, Equatable {
  case memoryMapTruncated(requiredBytes: UInt64, providedBytes: UInt64)
  case malformedMemoryMap(entryIndex: Int)
  case incompleteMemoryMap
  case rsdpInUsableMemory
  case uncoveredRSDP
  case xsdtInUsableMemory
  case uncoveredXSDT
  case tpm2InUsableMemory
  case uncoveredTPM2
  case controlAreaInUsableMemory
}

/// Bind the complete checksum-covered RSDP/XSDT/TPM2 chain against immutable
/// memory ownership. Device memory need not be covered by RAM entries, but no
/// byte of a control structure may be allocator-owned.
@_semantics("tarwin.context.any")
@unsafe func bindACPITPM2Ownership(
  location: ACPITPM2Location, interface: ACPITPM2Interface?,
  map: UnsafeRawBufferPointer, mapCount: UInt64
) -> Result<Void, ACPITPM2OwnershipFailure> {
  let (neededMapBytes, overflow) = mapCount.multipliedReportingOverflow(by: 32)
  guard !overflow, neededMapBytes <= UInt64(map.count) else {
    return .failure(
      .memoryMapTruncated(requiredBytes: neededMapBytes, providedBytes: UInt64(map.count)))
  }
  var cursor = beginMemoryMap(mapCount, available: UInt64(map.count))
  var rsdpCovered: UInt64 = 0
  var xsdtCovered: UInt64 = 0
  var tpm2Covered: UInt64 = 0
  var rsdpInUsable = false
  var xsdtInUsable = false
  var tpm2InUsable = false
  var controlInUsable = false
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
    let kind = UInt32(truncatingIfNeeded: flags)
    let attributes = UInt32(truncatingIfNeeded: flags >> 32)
    let backing = bootFirmwareTableBackingKind(kind, attributes: attributes)
    let rsdpOverlap = bootOwnershipOverlap(
      location.rsdpAddress, ACPIFirmwareTableLayout.rsdpBytes, base, length)
    if rsdpOverlap != 0 {
      if kind == 0 { rsdpInUsable = true }
      if backing {
        rsdpCovered = bootOwnershipCoverage(
          current: rsdpCovered, overlap: rsdpOverlap,
          needed: ACPIFirmwareTableLayout.rsdpBytes)
      }
    }
    let xsdtOverlap = bootOwnershipOverlap(
      location.xsdtAddress, location.xsdtBytes, base, length)
    if xsdtOverlap != 0 {
      if kind == 0 { xsdtInUsable = true }
      if backing {
        xsdtCovered = bootOwnershipCoverage(
          current: xsdtCovered, overlap: xsdtOverlap, needed: location.xsdtBytes)
      }
    }
    if let tableAddress = location.tpm2Address {
      let overlap = bootOwnershipOverlap(tableAddress, location.tpm2Bytes, base, length)
      if overlap != 0 {
        if kind == 0 { tpm2InUsable = true }
        if backing {
          tpm2Covered = bootOwnershipCoverage(
            current: tpm2Covered, overlap: overlap, needed: location.tpm2Bytes)
        }
      }
    }
    if kind == 0, let control = interface?.controlAddress, control != 0,
      bootOwnershipOverlap(control, acpiTPM2ControlAreaBytes, base, length) != 0
    { controlInUsable = true }
  }
  guard completeMemoryMap(cursor) else { return .failure(.incompleteMemoryMap) }
  if rsdpInUsable { return .failure(.rsdpInUsableMemory) }
  if xsdtInUsable { return .failure(.xsdtInUsableMemory) }
  if tpm2InUsable { return .failure(.tpm2InUsableMemory) }
  if controlInUsable { return .failure(.controlAreaInUsableMemory) }
  guard rsdpCovered == ACPIFirmwareTableLayout.rsdpBytes else { return .failure(.uncoveredRSDP) }
  guard xsdtCovered == location.xsdtBytes else { return .failure(.uncoveredXSDT) }
  if location.tpm2Address != nil {
    guard tpm2Covered == location.tpm2Bytes else { return .failure(.uncoveredTPM2) }
  }
  return .success(())
}
