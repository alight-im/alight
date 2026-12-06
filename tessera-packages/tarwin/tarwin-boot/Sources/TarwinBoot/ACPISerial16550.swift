import KCore

/// The address space in which ACPI publishes one 16550A register window.
///
/// The values are evidence for architecture code, not authority to access the
/// window. A memory-space window still needs the architecture's device-memory
/// mapping; an I/O-space window still needs x64 port authority. ACPI itself
/// does not encode a register stride for the full 16550 interface, so the
/// interface type admitted here is only the byte-register form the UART driver
/// implements.
public enum ACPISerial16550AccessSpace: Equatable, Sendable {
  /// The register window is in physical memory.
  case systemMemory
  /// The register window is in the architecture's system I/O space.
  case systemIO
}

/// Firmware evidence for one 16550A-compatible serial-console register
/// window. Admission proves the table envelope and configuration encoding;
/// it does not map memory, claim an I/O port range or touch the UART.
public struct ACPISerial16550Console: Equatable, Sendable {
  /// Address space of the register window.
  public let accessSpace: ACPISerial16550AccessSpace
  /// Base address of the eight byte-wide 16550 registers in `accessSpace`.
  public let baseAddress: UInt64
  /// Firmware's baud-rate evidence: the revision-4 precise rate when present,
  /// otherwise the rate named by the legacy enumeration. The UART transport
  /// deliberately preserves the divisor firmware programmed rather than
  /// reprogramming baud during early boot.
  public let baudRate: UInt32?
  /// Firmware's UART clock frequency in hertz when the table supplies a
  /// determinate one. This is evidence for later full drivers; the early
  /// polled transport does not perform time or divisor calibration.
  public let uartClockFrequency: UInt32?

  init(
    accessSpace: ACPISerial16550AccessSpace, baseAddress: UInt64,
    baudRate: UInt32?, uartClockFrequency: UInt32?
  ) {
    self.accessSpace = accessSpace
    self.baseAddress = baseAddress
    self.baudRate = baudRate
    self.uartClockFrequency = uartClockFrequency
  }
}

/// The exact reason one SPCR table cannot be serial-console evidence.
///
/// These are firmware-table malformation or exact unsupported-evidence cases.
/// A valid table that describes another UART interface is not malformed: it
/// produces no 16550 artifact, just as an absent SPCR produces none.
public enum ACPISPCRTableFailure: Error, Equatable {
  /// The table signature is not `SPCR`.
  case invalidSignature(UInt32)
  /// The revision predates the DBG2 serial subtype encoding or is newer
  /// than the revision this train can interpret exactly.
  case unsupportedRevision(UInt8)
  /// The declared length does not cover the fixed fields of the table's
  /// revision.
  case tableTooSmall(length: UInt32, requiredBytes: UInt64)
  /// The declared bytes run beyond the caller-pinned physical window.
  case tableTruncated(length: UInt32, availableBytes: UInt64)
  /// The checksum does not cover exactly the declared table bytes.
  case checksumMismatch
  /// Reserved bytes at offsets 37 through 39 are nonzero.
  case nonzeroReserved(offset: UInt64)
  /// The generic address structure is neither all zero (redirection
  /// disabled) nor a coherent nonzero register-window description.
  case malformedBaseAddress
  /// The address-space identifier is neither system memory nor system I/O.
  case unsupportedAccessSpace(UInt8)
  /// The register bit width is not the byte width of the full 16550
  /// register interface.
  case invalidRegisterBitWidth(UInt8)
  /// The register bit offset is nonzero, so the base cannot name the first
  /// byte-wide register exactly.
  case invalidRegisterBitOffset(UInt8)
  /// The generic access size is neither legacy/undefined nor byte access.
  case invalidAccessSize(UInt8)
  /// The eight architectural registers cannot form a representable
  /// contiguous extent from the published base.
  case malformedRegisterWindow(baseAddress: UInt64)
  /// Interrupt-type bits the specification reserves are nonzero. Interrupt
  /// delivery is irrelevant to the polled transport, but reserved-set
  /// firmware is not exact evidence for the rest of the encoding.
  case nonzeroInterruptTypeReserved(bits: UInt8)
  /// The PC-AT IRQ byte is outside the valid set while the corresponding
  /// interrupt-type bit says it is meaningful.
  case invalidIRQ(UInt8)
  /// The configured baud-rate enumeration is reserved.
  case invalidConfiguredBaudRate(UInt8)
  /// The parity byte is reserved. The early transport programs 8N1, so only
  /// the no-parity encoding defined by the table is exact input evidence.
  case invalidParity(UInt8)
  /// The stop-bit byte is reserved. The early transport programs one stop
  /// bit, so only that encoding is exact input evidence.
  case invalidStopBits(UInt8)
  /// Flow-control requirement bits are nonzero. The early transport is a
  /// bounded transmitter and does not implement DCD, RTS/CTS or XON/XOFF
  /// flow control, so accepting such firmware evidence would silently
  /// change the console contract.
  case unsupportedFlowControl(bits: UInt8)
  /// Flow-control bits the specification reserves are nonzero.
  case nonzeroFlowControlReserved(bits: UInt8)
  /// The terminal-type byte is outside the values defined by the table.
  case invalidTerminalType(UInt8)
  /// The language byte is nonzero; the specification requires zero.
  case nonzeroLanguage(UInt8)
  /// PCI vendor and device identity are not consistently both present or
  /// both absent.
  case inconsistentPCIIdentity(vendorID: UInt16, deviceID: UInt16)
  /// Bytes that must be zero when the UART is not a PCI function are not.
  case nonzeroNonPCIField(offset: UInt64)
  /// PCI flag bits the specification reserves are nonzero.
  case nonzeroPCIFlagsReserved(bits: UInt32)
  /// Revision 2 carries a nonzero UART clock frequency even though that
  /// field is required to be zero before revision 3.
  case nonzeroRevision2ClockFrequency(UInt32)
  /// Revision 4 supplies both the legacy configured-baud enumeration and a
  /// precise nonzero baud rate. The precise field is defined to override
  /// only when the legacy field is zero.
  case conflictingBaudRates(configured: UInt8, precise: UInt32)
  /// The revision-4 namespace string does not fit inside the declared table
  /// or does not end in NUL within its declared byte length.
  case malformedNamespaceString
}

/// The exact reason the ACPI root chain cannot publish 16550 serial-console
/// evidence. General envelope failures keep their existing root-chain
/// evidence terms; table-specific failures are the SPCR cases above.
public enum ACPISerial16550DiscoveryFailure: Error, Equatable {
  /// The unchanged failure evidence of RSDP and XSDT validation. An entry
  /// outside the pinned window refuses discovery because it cannot be proven
  /// not to name a second SPCR.
  case firmware(ACPIFirmwareDiscoveryFailure)
  /// More than one XSDT child carries the SPCR signature. Either could be
  /// the console firmware means, so the mechanism is ambiguous rather than
  /// doubled.
  case duplicateSPCR(entryIndex: Int)
  /// The one SPCR table's own bytes are malformed or describe requirements
  /// the bounded 16550 transport cannot implement.
  case table(ACPISPCRTableFailure)
}

/// The checksum-valid SPCR chain consumed by discovery. The root and XSDT
/// extents are retained exactly as the other ACPI mechanisms retain them, so
/// ownership binding never re-reads mutable memory to reconstruct which bytes
/// were evidence — including when a valid table produces no 16550 artifact.
struct ACPISerialConsoleLocation: Equatable, Sendable {
  /// Physical address of the SPCR table's first byte, or nil when the XSDT
  /// publishes no SPCR. Even in the nil case the root and XSDT extents below
  /// are the evidence for that absence.
  let spcrAddress: UInt64?
  /// Declared checksum-covered byte length of the SPCR table, or nil with
  /// its address when no table exists.
  let spcrBytes: UInt64?
  /// Index of the XSDT entry that named the table, or nil with the table.
  let xsdtEntryIndex: Int?
  /// Physical address of the checksum-valid RSDP.
  let rsdpAddress: UInt64
  /// Physical address of the checksum-valid XSDT.
  let xsdtAddress: UInt64
  /// Declared checksum-covered byte length of the XSDT.
  let xsdtBytes: UInt64
}

/// Complete discovery evidence: the checksum-covered root-chain location and
/// the optional 16550 artifact decoded from it. A valid chain can carry no
/// artifact when it publishes no SPCR, when the table disables redirection,
/// or when its interface is not the full 16550 form.
struct ACPISerialConsoleDiscoveryEvidence: Equatable, Sendable {
  let console: ACPISerial16550Console?
  let location: ACPISerialConsoleLocation
}

private enum ACPISPCRLayout {
  /// `SPCR` as the little-endian word of its four signature bytes.
  static let signature: UInt32 = 0x5243_5053
  /// Fixed table bytes through the UART clock frequency. Revisions 2 and 3
  /// end here; revision 4 continues with precise baud and namespace fields.
  static let revision3Bytes: UInt64 = 80
  /// Fixed table bytes through the namespace-string location fields.
  static let revision4FixedBytes: UInt64 = 88
  /// Byte length of the ACPI generic address structure.
  static let genericAddressBytes = 12
  /// Byte length of the eight architectural 16550 registers admitted here.
  static let registerWindowBytes: UInt64 = 8
}

private func configuredBaudRate(_ encoded: UInt8) -> Result<UInt32?, ACPISPCRTableFailure> {
  switch encoded {
  case 0: return .success(nil)
  case 3: return .success(9_600)
  case 4: return .success(19_200)
  case 6: return .success(57_600)
  case 7: return .success(115_200)
  default: return .failure(.invalidConfiguredBaudRate(encoded))
  }
}

private func validPCATIRQ(_ irq: UInt8) -> Bool {
  (2...7).contains(irq) || (9...12).contains(irq) || irq == 14 || irq == 15
}

/// Validate one SPCR table whose physical bytes are indexed from zero in
/// `table` and whose declared length is `length`. Success is nil when the
/// table validly disables redirection or names a non-16550 UART interface.
@_semantics("tarwin.context.any")
private func scanSPCRTable<S: ByteSource>(
  _ table: S, length: UInt32, availableBytes: UInt64
) -> Result<ACPISerial16550Console?, ACPISPCRTableFailure> {
  let signature = UInt32(truncatingIfNeeded: little(table, at: 0, bytes: 4))
  guard signature == ACPISPCRLayout.signature else {
    return .failure(.invalidSignature(signature))
  }
  let revision = table.byteAt(8)
  guard revision >= 2 && revision <= 4 else {
    return .failure(.unsupportedRevision(revision))
  }
  let requiredFixedBytes = revision == 4
    ? ACPISPCRLayout.revision4FixedBytes : ACPISPCRLayout.revision3Bytes
  guard UInt64(length) >= requiredFixedBytes else {
    return .failure(.tableTooSmall(length: length, requiredBytes: requiredFixedBytes))
  }
  guard UInt64(length) <= availableBytes else {
    return .failure(.tableTruncated(length: length, availableBytes: availableBytes))
  }
  guard acpiChecksumValid(table, bytes: UInt64(length)) else {
    return .failure(.checksumMismatch)
  }
  for offset in UInt64(37)..<UInt64(40) where table.byteAt(offset) != 0 {
    return .failure(.nonzeroReserved(offset: offset))
  }

  let interfaceType = table.byteAt(36)
  // Generic Address Structure: space, bit width, bit offset, access size and
  // then the 64-bit base. All twelve bytes zero is the defined disabled form.
  var gasZero = true
  for offset in UInt64(40)..<UInt64(52) where table.byteAt(offset) != 0 { gasZero = false }
  let addressSpace = table.byteAt(40)
  let bitWidth = table.byteAt(41)
  let bitOffset = table.byteAt(42)
  let accessSize = table.byteAt(43)
  let baseAddress = little(table, at: 44, bytes: 8)
  if gasZero {
    // Redirection is disabled. The rest of the table still has to be exact
    // because those fields describe what firmware used before disabling it.
  } else {
    guard addressSpace == 0 || addressSpace == 1 else {
      return .failure(.unsupportedAccessSpace(addressSpace))
    }
    guard bitWidth == 8 else { return .failure(.invalidRegisterBitWidth(bitWidth)) }
    guard bitOffset == 0 else { return .failure(.invalidRegisterBitOffset(bitOffset)) }
    guard accessSize == 0 || accessSize == 1 else {
      return .failure(.invalidAccessSize(accessSize))
    }
    guard baseAddress != 0 else { return .failure(.malformedBaseAddress) }
    guard validExtent(baseAddress, length: ACPISPCRLayout.registerWindowBytes) else {
      return .failure(.malformedRegisterWindow(baseAddress: baseAddress))
    }
  }

  let interruptType = table.byteAt(52)
  let interruptReserved = interruptType & 0b1110_0000
  guard interruptReserved == 0 else {
    return .failure(.nonzeroInterruptTypeReserved(bits: interruptReserved))
  }
  let irq = table.byteAt(53)
  if interruptType & 1 != 0 {
    guard validPCATIRQ(irq) else { return .failure(.invalidIRQ(irq)) }
  }

  let configuredEncoded = table.byteAt(58)
  let configuredRate: UInt32?
  switch configuredBaudRate(configuredEncoded) {
  case .success(let rate): configuredRate = rate
  case .failure(let failure): return .failure(failure)
  }
  guard table.byteAt(59) == 0 else { return .failure(.invalidParity(table.byteAt(59))) }
  guard table.byteAt(60) == 1 else { return .failure(.invalidStopBits(table.byteAt(60))) }
  let flowControl = table.byteAt(61)
  let flowReserved = flowControl & 0b1111_1000
  guard flowReserved == 0 else {
    return .failure(.nonzeroFlowControlReserved(bits: flowReserved))
  }
  guard flowControl == 0 else {
    return .failure(.unsupportedFlowControl(bits: flowControl))
  }
  guard table.byteAt(62) <= 3 else { return .failure(.invalidTerminalType(table.byteAt(62))) }
  guard table.byteAt(63) == 0 else { return .failure(.nonzeroLanguage(table.byteAt(63))) }

  let deviceID = UInt16(truncatingIfNeeded: little(table, at: 64, bytes: 2))
  let vendorID = UInt16(truncatingIfNeeded: little(table, at: 66, bytes: 2))
  let pciDevice = vendorID != 0xffff || deviceID != 0xffff
  guard (vendorID == 0xffff) == (deviceID == 0xffff)
  else { return .failure(.inconsistentPCIIdentity(vendorID: vendorID, deviceID: deviceID)) }
  if !pciDevice {
    for offset in [UInt64(68), UInt64(69), UInt64(70), UInt64(75)]
    where table.byteAt(offset) != 0 {
      return .failure(.nonzeroNonPCIField(offset: offset))
    }
  }
  let pciFlags = UInt32(truncatingIfNeeded: little(table, at: 71, bytes: 4))
  let pciFlagsReserved = pciFlags & ~UInt32(1)
  guard pciFlagsReserved == 0 else {
    return .failure(.nonzeroPCIFlagsReserved(bits: pciFlagsReserved))
  }
  if !pciDevice && pciFlags != 0 { return .failure(.nonzeroNonPCIField(offset: 71)) }

  let clockFrequency = UInt32(truncatingIfNeeded: little(table, at: 76, bytes: 4))
  if revision == 2 {
    guard clockFrequency == 0 else {
      return .failure(.nonzeroRevision2ClockFrequency(clockFrequency))
    }
  }
  var baudRate = configuredRate
  if revision == 4 {
    let precise = UInt32(truncatingIfNeeded: little(table, at: 80, bytes: 4))
    if precise != 0 {
      guard configuredEncoded == 0 else {
        return .failure(.conflictingBaudRates(configured: configuredEncoded, precise: precise))
      }
      baudRate = precise
    }
    let namespaceLength = little(table, at: 84, bytes: 2)
    let namespaceOffset = little(table, at: 86, bytes: 2)
    guard namespaceLength != 0,
      namespaceOffset < UInt64(length),
      namespaceLength <= UInt64(length) - namespaceOffset,
      table.byteAt(namespaceOffset) != 0,
      table.byteAt(namespaceOffset + namespaceLength - 1) == 0
    else { return .failure(.malformedNamespaceString) }
    var namespaceTerminated = false
    for index in UInt64(0)..<namespaceLength {
      let byte = table.byteAt(namespaceOffset + index)
      if byte == 0 {
        namespaceTerminated = true
      } else if namespaceTerminated || byte < 0x20 || byte > 0x7e {
        return .failure(.malformedNamespaceString)
      }
    }
    guard namespaceTerminated else { return .failure(.malformedNamespaceString) }
  }

  guard !gasZero else { return .success(nil) }
  // In revision 2 and later the interface byte carries the DBG2 serial-port
  // subtype. Subtype zero is the full 16550 register interface. Other valid
  // UART interfaces are simply not evidence for this driver.
  guard interfaceType == 0 else { return .success(nil) }
  let space: ACPISerial16550AccessSpace = addressSpace == 0 ? .systemMemory : .systemIO
  return .success(ACPISerial16550Console(
    accessSpace: space, baseAddress: baseAddress,
    baudRate: baudRate,
    uartClockFrequency: clockFrequency == 0 ? nil : clockFrequency))
}

/// Locate and scan ACPI serial-console evidence while retaining the complete
/// checksum-covered root-chain location. Absence of an SPCR is success nil;
/// a valid SPCR that disables redirection or describes another UART interface
/// retains its table location as negative machine evidence but carries no
/// 16550 artifact.
@_semantics("tarwin.context.any")
func locateACPISerial16550Console<S: ByteSource>(
  _ source: S, rsdp: UInt64
) -> Result<ACPISerialConsoleDiscoveryEvidence, ACPISerial16550DiscoveryFailure> {
  func firmware(_ failure: ACPIFirmwareDiscoveryFailure)
    -> Result<ACPISerialConsoleDiscoveryEvidence, ACPISerial16550DiscoveryFailure>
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
  let rsdpSignature = little(rsdpWindow, at: 0, bytes: 8)
  guard rsdpSignature == ACPIFirmwareTableLayout.rsdpSignature else {
    return firmware(.invalidRSDPSignature(rsdpSignature))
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
  let xsdtSignature = UInt32(truncatingIfNeeded: little(xsdt, at: 0, bytes: 4))
  guard xsdtSignature == ACPIFirmwareTableLayout.xsdtSignature else {
    return firmware(.invalidXSDTSignature(xsdtSignature))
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

  var spcrAddress: UInt64?
  var spcrEntryIndex = 0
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
    let signature = UInt32(truncatingIfNeeded: little(child, at: 0, bytes: 4))
    if signature == ACPISPCRLayout.signature {
      guard spcrAddress == nil else { return .failure(.duplicateSPCR(entryIndex: entryIndex)) }
      spcrAddress = entry
      spcrEntryIndex = entryIndex
    }
    position += 8
    entryIndex += 1
  }
  var console: ACPISerial16550Console?
  var spcrBytes: UInt64?
  var discoveredEntryIndex: Int?
  if let spcrAddress {
    let availableHeaderBytes = source.byteCount() > spcrAddress
      ? source.byteCount() - spcrAddress : 0
    guard acpiAvailable(source, at: spcrAddress, bytes: ACPIFirmwareTableLayout.sdtHeaderBytes)
    else {
      return .failure(.table(.tableTruncated(
        length: UInt32(ACPIFirmwareTableLayout.sdtHeaderBytes),
        availableBytes: availableHeaderBytes)))
    }
    let spcr = WindowedSource(source: source, base: spcrAddress)
    let length = UInt32(truncatingIfNeeded: little(spcr, at: 4, bytes: 4))
    switch scanSPCRTable(spcr, length: length, availableBytes: availableHeaderBytes) {
    case .success(let scanned): console = scanned
    case .failure(let failure): return .failure(.table(failure))
    }
    spcrBytes = UInt64(length)
    discoveredEntryIndex = spcrEntryIndex
  }
  return .success(ACPISerialConsoleDiscoveryEvidence(
    console: console,
    location: ACPISerialConsoleLocation(
      spcrAddress: spcrAddress, spcrBytes: spcrBytes, xsdtEntryIndex: discoveredEntryIndex,
      rsdpAddress: rsdp, xsdtAddress: xsdtPointer, xsdtBytes: UInt64(xsdtLength))))
}

/// Locate and admit ACPI's 16550 serial-console evidence through the
/// checksum-valid RSDP and XSDT chain. Success nil means either no SPCR is
/// published, redirection is disabled, or the valid table describes another
/// UART interface. This compatibility surface does not bind memory ownership;
/// the early-boot composition uses the locating form and binds the complete
/// chain before admitting the artifact.
@_semantics("tarwin.context.any")
public func admitACPISerial16550Console<S: ByteSource>(
  _ source: S, rsdp: UInt64
) -> Result<ACPISerial16550Console?, ACPISerial16550DiscoveryFailure> {
  switch locateACPISerial16550Console(source, rsdp: rsdp) {
  case .success(let evidence): return .success(evidence.console)
  case .failure(let failure): return .failure(failure)
  }
}
