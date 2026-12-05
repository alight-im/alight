import KCore

/// ACPI table layout constants the kernel needs before it can trust the
/// firmware processor inventory. Addresses in this file are physical
/// addresses, and every byte source is indexed by the physical address it
/// maps: validation never follows a table pointer into memory outside the
/// caller's pinned window.
public enum ACPIFirmwareTableLayout {
  /// Byte length of the extended (revision-2) RSDP: 20 original bytes plus
  /// the 16-byte extended area.
  public static let rsdpBytes: UInt64 = 36
  /// The RSDP's eight signature bytes, "RSD PTR " as a little-endian word.
  public static let rsdpSignature: UInt64 = 0x2052_5450_2044_5352
  /// Byte length of the standard ACPI system-description-table header that
  /// prefixes every XSDT child table.
  public static let sdtHeaderBytes: UInt64 = 36
  /// Smallest byte length a MADT may carry: header plus the 8-byte
  /// interrupt-controller fields.
  public static let madtMinimumBytes: UInt64 = 44
  /// The XSDT's four signature bytes, "XSDT" little-endian.
  public static let xsdtSignature: UInt32 = 0x5444_5358
  /// The MADT's four signature bytes, "APIC" little-endian.
  public static let madtSignature: UInt32 = 0x4349_5041
}

/// The exact reason the ACPI root chain cannot name a trustworthy MADT.
/// The failures are structural firmware evidence. Nothing here retries,
/// guesses a table address or falls back to a device tree: on a handoff
/// whose ACPI root is present, corrupt ACPI is the machine's exact boot
/// refusal.
public enum ACPIFirmwareDiscoveryFailure: Error, Equatable {
  case nullRSDP
  case misalignedRSDP(UInt64)
  case rsdpOutsideWindow(pointer: UInt64, requiredBytes: UInt64, windowBytes: UInt64)
  case invalidRSDPSignature(UInt64)
  case unsupportedRSDPRevision(UInt8)
  case rsdpChecksumMismatch
  case invalidRSDPExtendedLength(UInt32)
  case rsdpExtendedChecksumMismatch
  case nonzeroRSDPReserved
  case nullXSDTPointer
  case xsdtOutsideWindow(pointer: UInt64, requiredBytes: UInt64, windowBytes: UInt64)
  case invalidXSDTSignature(UInt32)
  case xsdtHeaderTooSmall(length: UInt32)
  case xsdtLengthNotEntryAligned(length: UInt32)
  case xsdtTruncated(length: UInt32, availableBytes: UInt64)
  case xsdtChecksumMismatch
  case nullXSDTEntry(index: Int)
  case xsdtEntryOutsideWindow(index: Int, pointer: UInt64, windowBytes: UInt64)
  case missingMADT
  case duplicateMADT(entryIndex: Int)
  case madtOutsideWindow(pointer: UInt64, requiredBytes: UInt64, windowBytes: UInt64)
  case madtTruncated(length: UInt32, availableBytes: UInt64)
  case madtHeaderTooSmall(length: UInt32)
  case madtChecksumMismatch
}

/// The checksum-valid MADT found through the checksum-valid RSDP and XSDT
/// chain. `byteCount` is the length carried by the MADT header; the table's
/// internal record and inventory validation remain the parser's proof. The
/// root and XSDT extents are the exact checksum-covered chain bytes the
/// location proof consumed, so memory-ownership binding never has to
/// re-read mutable table memory to learn how long the chain was.
public struct ACPIMADTLocation: Equatable, Sendable {
  /// Physical address of the MADT's first byte.
  public let physicalAddress: UInt64
  /// Byte length carried by the MADT header; covers the record stream the
  /// inventory parser consumes.
  public let byteCount: UInt64
  /// Index of the XSDT entry that named this MADT, for exact failure and
  /// deduplication evidence.
  public let xsdtEntryIndex: Int
  /// Physical address of the checksum-valid RSDP the chain started from.
  public let rsdpAddress: UInt64
  /// Physical address of the checksum-valid XSDT.
  public let xsdtAddress: UInt64
  /// Byte length of the XSDT exactly as its header declared it.
  public let xsdtBytes: UInt64

  init(
    physicalAddress: UInt64, byteCount: UInt64, xsdtEntryIndex: Int,
    rsdpAddress: UInt64, xsdtAddress: UInt64, xsdtBytes: UInt64
  ) {
    self.physicalAddress = physicalAddress
    self.byteCount = byteCount
    self.xsdtEntryIndex = xsdtEntryIndex
    self.rsdpAddress = rsdpAddress
    self.xsdtAddress = xsdtAddress
    self.xsdtBytes = xsdtBytes
  }
}

func acpiChecksumValid<S: ByteSource>(_ source: S, bytes: UInt64) -> Bool {
  var sum: UInt8 = 0
  for index in 0..<bytes { sum &+= source.byteAt(index) }
  return sum == 0
}

func acpiAvailable<S: ByteSource>(_ source: S, at address: UInt64, bytes: UInt64) -> Bool {
  let count = source.byteCount()
  return address <= count && count - address >= bytes
}

/// Locate the machine's multiple APIC description table through the ACPI
/// root chain, validating every envelope before using it. The root checksum
/// is checked in both its twenty-byte original form and its thirty-six-byte
/// extended form; the XSDT checksum covers exactly its header length; every
/// XSDT entry must either be inspectable inside the caller's pinned physical
/// window or refuse discovery. Non-MADT child tables are not interpreted:
/// their own consumers owe their own validation, while an uninspectable
/// entry cannot be proven not to name a second MADT.
///
/// Exactly one MADT is required. ACPI permits a machine to publish no
/// processor table only in the sense that bytes can say so; Tarwin cannot
/// boot a machine with no firmware CPU inventory, so absence is exact boot
/// failure evidence rather than an empty inventory.
@_semantics("tarwin.context.any")
public func locateACPIMADT<S: ByteSource>(
  _ source: S, rsdp: UInt64
) -> Result<ACPIMADTLocation, ACPIFirmwareDiscoveryFailure> {
  let windowBytes = source.byteCount()
  guard rsdp != 0 else { return .failure(.nullRSDP) }
  guard alignedTo(rsdp, alignment: 16) else { return .failure(.misalignedRSDP(rsdp)) }
  guard acpiAvailable(source, at: rsdp, bytes: ACPIFirmwareTableLayout.rsdpBytes) else {
    return .failure(.rsdpOutsideWindow(
      pointer: rsdp, requiredBytes: ACPIFirmwareTableLayout.rsdpBytes,
      windowBytes: windowBytes))
  }

  let rsdpWindow = WindowedSource(source: source, base: rsdp)
  let rsdpSignature = little(rsdpWindow, at: 0, bytes: 8)
  guard rsdpSignature == ACPIFirmwareTableLayout.rsdpSignature else {
    return .failure(.invalidRSDPSignature(rsdpSignature))
  }
  let revision = rsdpWindow.byteAt(15)
  guard revision == 2 else { return .failure(.unsupportedRSDPRevision(revision)) }
  guard acpiChecksumValid(rsdpWindow, bytes: 20) else {
    return .failure(.rsdpChecksumMismatch)
  }
  let rsdpLength = UInt32(truncatingIfNeeded: little(rsdpWindow, at: 20, bytes: 4))
  guard UInt64(rsdpLength) == ACPIFirmwareTableLayout.rsdpBytes else {
    return .failure(.invalidRSDPExtendedLength(rsdpLength))
  }
  guard acpiChecksumValid(rsdpWindow, bytes: ACPIFirmwareTableLayout.rsdpBytes) else {
    return .failure(.rsdpExtendedChecksumMismatch)
  }
  guard little(rsdpWindow, at: 33, bytes: 3) == 0 else {
    return .failure(.nonzeroRSDPReserved)
  }

  let xsdtPointer = little(rsdpWindow, at: 24, bytes: 8)
  guard xsdtPointer != 0 else { return .failure(.nullXSDTPointer) }
  guard acpiAvailable(source, at: xsdtPointer, bytes: ACPIFirmwareTableLayout.sdtHeaderBytes)
  else {
    return .failure(.xsdtOutsideWindow(
      pointer: xsdtPointer, requiredBytes: ACPIFirmwareTableLayout.sdtHeaderBytes,
      windowBytes: windowBytes))
  }

  let xsdt = WindowedSource(source: source, base: xsdtPointer)
  let xsdtSignature = UInt32(truncatingIfNeeded: little(xsdt, at: 0, bytes: 4))
  guard xsdtSignature == ACPIFirmwareTableLayout.xsdtSignature else {
    return .failure(.invalidXSDTSignature(xsdtSignature))
  }
  let xsdtLength = UInt32(truncatingIfNeeded: little(xsdt, at: 4, bytes: 4))
  guard UInt64(xsdtLength) >= ACPIFirmwareTableLayout.sdtHeaderBytes else {
    return .failure(.xsdtHeaderTooSmall(length: xsdtLength))
  }
  guard (UInt64(xsdtLength) - ACPIFirmwareTableLayout.sdtHeaderBytes) % 8 == 0 else {
    return .failure(.xsdtLengthNotEntryAligned(length: xsdtLength))
  }
  let availableXSDTBytes = source.byteCount() - xsdtPointer
  guard UInt64(xsdtLength) <= availableXSDTBytes else {
    return .failure(.xsdtTruncated(length: xsdtLength, availableBytes: availableXSDTBytes))
  }
  guard acpiChecksumValid(xsdt, bytes: UInt64(xsdtLength)) else {
    return .failure(.xsdtChecksumMismatch)
  }

  var location: ACPIMADTLocation?
  var position: UInt64 = ACPIFirmwareTableLayout.sdtHeaderBytes
  var entryIndex = 0
  while position < UInt64(xsdtLength) {
    let entry = little(xsdt, at: position, bytes: 8)
    guard entry != 0 else { return .failure(.nullXSDTEntry(index: entryIndex)) }
    guard acpiAvailable(source, at: entry, bytes: 4) else {
      return .failure(.xsdtEntryOutsideWindow(
        index: entryIndex, pointer: entry, windowBytes: windowBytes))
    }
    let child = WindowedSource(source: source, base: entry)
    let signature = UInt32(truncatingIfNeeded: little(child, at: 0, bytes: 4))
    if signature == ACPIFirmwareTableLayout.madtSignature {
      guard location == nil else { return .failure(.duplicateMADT(entryIndex: entryIndex)) }
      guard acpiAvailable(source, at: entry, bytes: ACPIFirmwareTableLayout.sdtHeaderBytes)
      else {
        return .failure(.madtOutsideWindow(
          pointer: entry, requiredBytes: ACPIFirmwareTableLayout.sdtHeaderBytes,
          windowBytes: windowBytes))
      }
      let length = UInt32(truncatingIfNeeded: little(child, at: 4, bytes: 4))
      guard UInt64(length) >= ACPIFirmwareTableLayout.madtMinimumBytes else {
        return .failure(.madtHeaderTooSmall(length: length))
      }
      let availableMADTBytes = source.byteCount() - entry
      guard UInt64(length) <= availableMADTBytes else {
        return .failure(.madtTruncated(length: length, availableBytes: availableMADTBytes))
      }
      guard acpiChecksumValid(child, bytes: UInt64(length)) else {
        return .failure(.madtChecksumMismatch)
      }
      location = ACPIMADTLocation(
        physicalAddress: entry, byteCount: UInt64(length), xsdtEntryIndex: entryIndex,
        rsdpAddress: rsdp, xsdtAddress: xsdtPointer, xsdtBytes: UInt64(xsdtLength))
    }
    position += 8
    entryIndex += 1
  }

  guard let location else { return .failure(.missingMADT) }
  return .success(location)
}

/// The validated x64 ACPI multiprocessor-wakeup mechanism. The mailbox page
/// is physical memory the caller has pinned and validated; the reset vector
/// is carried as ACPI evidence for returning a processor to mailbox polling,
/// but Tarwin's one-shot boot startup does not use it.
public struct ACPIMultiprocessorWakeupMailbox: Equatable, Sendable {
  /// Byte length of one mailbox page; the mailbox address must be aligned
  /// to this size.
  public static let mailboxBytes: UInt64 = 4096

  /// Physical base address of the 4 KiB wakeup-mailbox page.
  public let mailboxAddress: UInt64
  /// Physical address firmware jumps to when returning a processor to
  /// mailbox polling; carried as ACPI evidence but unused by Tarwin's
  /// one-shot startup.
  public let resetVector: UInt64
  /// Byte offset of the type-0x10 record inside its MADT, so failure and
  /// ownership evidence can name the exact record.
  public let madtRecordOffset: UInt64

  init(mailboxAddress: UInt64, resetVector: UInt64, madtRecordOffset: UInt64) {
    self.mailboxAddress = mailboxAddress
    self.resetVector = resetVector
    self.madtRecordOffset = madtRecordOffset
  }
}

/// The exact reason the MADT cannot publish x64's ACPI multiprocessor-wakeup
/// mechanism. A missing type-0x10 record is not a failure: it means firmware
/// offers no mailbox mechanism. Malformed type-0x10 evidence is a failure of
/// the mechanism as a whole, never a license to inspect a later record as if
/// the malformed one were absent.
public enum MADTX64WakeupMailboxFailure: Error, Equatable {
  case tableWindowTooSmall(requiredBytes: UInt64, providedBytes: UInt64)
  case invalidSignature(UInt32)
  case headerTooSmall(length: UInt64)
  case tableTruncated(length: UInt64, availableBytes: UInt64)
  case checksumMismatch
  case recordTruncated(offset: UInt64, remainingBytes: UInt64)
  case invalidRecordLength(offset: UInt64, length: UInt8)
  case invalidWakeupRecordLength(offset: UInt64, length: UInt8)
  case unsupportedWakeupMailboxVersion(offset: UInt64, version: UInt16)
  case nonzeroWakeupMailboxReserved(offset: UInt64)
  case duplicateWakeupMailbox(offset: UInt64)
  case nullWakeupMailboxAddress(offset: UInt64)
  case misalignedWakeupMailboxAddress(offset: UInt64, address: UInt64)
  case wakeupMailboxOutsideWindow(
    offset: UInt64, address: UInt64, requiredBytes: UInt64, windowBytes: UInt64)
}

private func scanMADTX64WakeupMailbox<S: ByteSource>(
  _ table: S, pinnedWindowBytes: UInt64
) -> Result<ACPIMultiprocessorWakeupMailbox?, MADTX64WakeupMailboxFailure> {
  guard table.byteCount() >= ACPIFirmwareTableLayout.madtMinimumBytes else {
    return .failure(.tableWindowTooSmall(
      requiredBytes: ACPIFirmwareTableLayout.madtMinimumBytes,
      providedBytes: table.byteCount()))
  }
  let signature = UInt32(truncatingIfNeeded: little(table, at: 0, bytes: 4))
  guard signature == ACPIFirmwareTableLayout.madtSignature else {
    return .failure(.invalidSignature(signature))
  }
  let end = little(table, at: 4, bytes: 4)
  guard end >= ACPIFirmwareTableLayout.madtMinimumBytes else {
    return .failure(.headerTooSmall(length: end))
  }
  guard end <= table.byteCount() else {
    return .failure(.tableTruncated(length: end, availableBytes: table.byteCount()))
  }
  guard acpiChecksumValid(table, bytes: end) else { return .failure(.checksumMismatch) }

  var found: ACPIMultiprocessorWakeupMailbox?
  var position = ACPIFirmwareTableLayout.madtMinimumBytes
  while position < end {
    guard end - position >= 2 else {
      return .failure(.recordTruncated(offset: position, remainingBytes: end - position))
    }
    let length = table.byteAt(position + 1)
    guard length >= 2 else {
      return .failure(.invalidRecordLength(offset: position, length: length))
    }
    let recordBytes = UInt64(length)
    guard recordBytes <= end - position else {
      return .failure(.recordTruncated(offset: position, remainingBytes: end - position))
    }

    if table.byteAt(position) == 0x10 {
      guard length == 24 else {
        return .failure(.invalidWakeupRecordLength(offset: position, length: length))
      }
      let version = UInt16(little(table, at: position + 2, bytes: 2))
      guard version == 1 else {
        return .failure(.unsupportedWakeupMailboxVersion(offset: position, version: version))
      }
      guard little(table, at: position + 4, bytes: 4) == 0 else {
        return .failure(.nonzeroWakeupMailboxReserved(offset: position))
      }
      guard found == nil else { return .failure(.duplicateWakeupMailbox(offset: position)) }
      let mailbox = little(table, at: position + 8, bytes: 8)
      let resetVector = little(table, at: position + 16, bytes: 8)
      guard mailbox != 0 else { return .failure(.nullWakeupMailboxAddress(offset: position)) }
      guard alignedTo(mailbox, alignment: ACPIMultiprocessorWakeupMailbox.mailboxBytes) else {
        return .failure(.misalignedWakeupMailboxAddress(offset: position, address: mailbox))
      }
      guard validExtent(mailbox, length: ACPIMultiprocessorWakeupMailbox.mailboxBytes),
        mailbox <= pinnedWindowBytes,
        pinnedWindowBytes - mailbox >= ACPIMultiprocessorWakeupMailbox.mailboxBytes
      else {
        return .failure(.wakeupMailboxOutsideWindow(
          offset: position, address: mailbox,
          requiredBytes: ACPIMultiprocessorWakeupMailbox.mailboxBytes,
          windowBytes: pinnedWindowBytes))
      }
      found = ACPIMultiprocessorWakeupMailbox(
        mailboxAddress: mailbox, resetVector: resetVector, madtRecordOffset: position)
    }
    position += recordBytes
  }
  return .success(found)
}

/// Admit the x64 ACPI multiprocessor-wakeup mechanism from an already located
/// MADT inside the caller's physical-address-indexed pinned window. The MADT
/// envelope is validated again at the point of use: a location is evidence of
/// where the table was found, not permission to trust unvalidated bytes.
@_semantics("tarwin.context.any")
public func admitMADTX64WakeupMailbox<S: ByteSource>(
  _ source: S, madt location: ACPIMADTLocation
) -> Result<ACPIMultiprocessorWakeupMailbox?, MADTX64WakeupMailboxFailure> {
  let available = source.byteCount() > location.physicalAddress
    ? source.byteCount() - location.physicalAddress : 0
  guard acpiAvailable(source, at: location.physicalAddress, bytes: location.byteCount) else {
    return .failure(.tableTruncated(length: location.byteCount, availableBytes: available))
  }
  return scanMADTX64WakeupMailbox(
    WindowedSource(source: source, base: location.physicalAddress),
    pinnedWindowBytes: source.byteCount())
}

/// The exact reason the ACPI root chain cannot publish x64's
/// multiprocessor-wakeup mechanism.
public enum ACPIX64WakeupMailboxDiscoveryFailure: Error, Equatable {
  case firmware(ACPIFirmwareDiscoveryFailure)
  case table(MADTX64WakeupMailboxFailure)
}

/// The checksum-valid root chain and mailbox scan consumed by x64
/// multiprocessor-wakeup discovery. The MADT location carries the exact
/// checksum-covered RSDP, XSDT and MADT extents, so a boot composition can
/// bind the discovery to immutable memory ownership without re-reading
/// mutable table memory to learn where the chain was.
struct ACPIX64WakeupMailboxDiscoveryEvidence: Equatable, Sendable {
  let mailbox: ACPIMultiprocessorWakeupMailbox?
  let madt: ACPIMADTLocation
}

/// Locate and scan x64's ACPI multiprocessor-wakeup mechanism while keeping
/// the exact root-chain evidence of the scan. This is the checked form the
/// early-boot composition uses before ownership binding; callers that do not
/// bind memory ownership should use the public admission below instead.
@_semantics("tarwin.context.any")
func locateACPIX64WakeupMailbox<S: ByteSource>(
  _ source: S, rsdp: UInt64
) -> Result<ACPIX64WakeupMailboxDiscoveryEvidence, ACPIX64WakeupMailboxDiscoveryFailure> {
  let location: ACPIMADTLocation
  switch locateACPIMADT(source, rsdp: rsdp) {
  case .success(let found): location = found
  case .failure(let failure): return .failure(.firmware(failure))
  }
  switch admitMADTX64WakeupMailbox(source, madt: location) {
  case .success(let mailbox):
    return .success(ACPIX64WakeupMailboxDiscoveryEvidence(mailbox: mailbox, madt: location))
  case .failure(let failure): return .failure(.table(failure))
  }
}

/// Locate and admit x64's ACPI multiprocessor-wakeup mechanism through the
/// same checksum-valid root chain used for processor inventory. A successful
/// nil means the machine has no mailbox mechanism; the universal
/// INIT-SIPI-SIPI transport remains the architecture's other spec-permitted
/// startup path.
@_semantics("tarwin.context.any")
public func admitACPIX64WakeupMailbox<S: ByteSource>(
  _ source: S, rsdp: UInt64
) -> Result<ACPIMultiprocessorWakeupMailbox?, ACPIX64WakeupMailboxDiscoveryFailure> {
  switch locateACPIX64WakeupMailbox(source, rsdp: rsdp) {
  case .success(let evidence): return .success(evidence.mailbox)
  case .failure(let failure): return .failure(failure)
  }
}

/// The exact reason ACPI processor discovery cannot produce an inventory:
/// either the root chain cannot locate a trustworthy MADT, or the located
/// MADT's own records are malformed.
public enum ACPIProcessorDiscoveryFailure: Error, Equatable {
  case firmware(ACPIFirmwareDiscoveryFailure)
  case inventory(MADTProcessorInventoryFailure)
}

/// The processor inventory admitted through the checksum-valid ACPI root
/// chain, carrying the exact chain extents so the composition can bind the
/// complete evidence to immutable memory ownership without a second parse.
public struct ACPIProcessorInventoryEvidence: Equatable, Sendable {
  /// Number of enabled processors admitted into inventory scratch.
  public let processorCount: Int
  /// The located MADT and the checksum-covered root-chain extents the
  /// inventory was parsed through.
  public let madt: ACPIMADTLocation

  init(processorCount: Int, madt: ACPIMADTLocation) {
    self.processorCount = processorCount
    self.madt = madt
  }
}

/// Admit the complete firmware processor inventory named by the ACPI root
/// chain. `source` is indexed by physical address and must pin every byte
/// the root chain can name. Inventory scratch is caller-owned, private and
/// exactly as temporary as the parser's output copy; a failure may have
/// written prefix entries but returns no count, so the caller must discard
/// the whole scratch population just as it does for `madtProcessors`.
@_semantics("tarwin.context.any")
public func admitACPIProcessors<S: ByteSource>(
  _ source: S, rsdp: UInt64, family: ProcessorFamily,
  into storage: UnsafeMutableBufferPointer<FirmwareProcessor>
) -> Result<ACPIProcessorInventoryEvidence, ACPIProcessorDiscoveryFailure> {
  let location: ACPIMADTLocation
  switch locateACPIMADT(source, rsdp: rsdp) {
  case .success(let found): location = found
  case .failure(let failure): return .failure(.firmware(failure))
  }
  switch admitMADTProcessors(
    WindowedSource(source: source, base: location.physicalAddress),
    family: family, into: storage)
  {
  case .success(let count):
    return .success(ACPIProcessorInventoryEvidence(processorCount: count, madt: location))
  case .failure(let failure): return .failure(.inventory(failure))
  }
}
