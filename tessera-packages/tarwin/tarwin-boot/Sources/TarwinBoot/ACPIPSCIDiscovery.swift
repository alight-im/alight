import KCore

/// The exact reason the ACPI root chain cannot publish aarch64's PSCI
/// mechanism. On a machine without a device tree the fixed ACPI hardware
/// description table is the only firmware evidence that PSCI exists and
/// that its conduit is the SMC form an EL2 kernel can ring. The chain
/// failures are the unchanged root-envelope evidence; the table failures
/// are the fixed table's own exact malformation.
public enum AArch64PSCIACPIFailure: Error, Equatable {
  /// The unchanged failure evidence of RSDP and XSDT envelope validation.
  /// An entry outside the pinned window refuses the whole discovery
  /// because it cannot be proven not to name a second fixed table.
  case firmware(ACPIFirmwareDiscoveryFailure)
  /// No XSDT child carries the fixed table signature. A machine whose
  /// ACPI root publishes no fixed table has no PSCI evidence at all, so
  /// absence is exact terminal evidence rather than an empty artifact.
  case missingFADT
  /// More than one XSDT child carries the fixed table signature.
  case duplicateFADT(entryIndex: Int)
  /// The fixed table's declared length does not cover the ARM boot
  /// architecture flags the evidence is read from.
  case fadtHeaderTooSmall(length: UInt32)
  /// The fixed table's declared bytes run past the pinned window.
  case fadtTruncated(length: UInt32, availableBytes: UInt64)
  /// The fixed table's checksum does not cover exactly its declared bytes.
  case fadtChecksumMismatch
  /// ARM boot architecture bits the specification reserves are nonzero.
  /// Reserved-set firmware is not a machine whose remaining flags can be
  /// trusted to mean what this revision of the interface defines.
  case nonzeroARMBootArchitectureReserved(bits: UInt16)
  /// The PSCI-compliant bit is clear. Firmware explicitly declares the
  /// machine has no PSCI, which is exact absent-mechanism evidence rather
  /// than a doorbell that might work anyway.
  case psciNotCompliant
  /// The PSCI-conduit bit names HVC rather than SMC. The kernel enters at
  /// EL2, where the hypervisor call reaches no secure monitor: the
  /// machine's PSCI is a guest interface, not one this kernel can use.
  case psciConduitNotSMC
}

private enum ACPIAArch64PSCIConstants {
  /// 'FACP' as the little-endian word of its four signature bytes.
  static let fadtSignature: UInt32 = 0x5043_4146
  /// Offset of the ARM boot architecture flags inside the fixed table.
  static let armBootArchitectureOffset: UInt64 = 109
  /// The fixed table must cover both flag bytes to be evidence at all.
  static let fadtMinimumBytes: UInt64 = 111
  /// Bit zero of the flags: the machine implements PSCI.
  static let psciCompliantBit: UInt16 = 1
  /// Bit one of the flags: the conduit is HVC rather than SMC.
  static let psciUseHVCBit: UInt16 = 2
}

/// The checksum-valid fixed table found through the checksum-valid RSDP
/// and XSDT chain, carrying the exact chain extents the one-pass discovery
/// consumed. The root and XSDT extents are the checksum-covered chain bytes
/// and the fixed-table extent is its declared length, so memory-ownership
/// binding never has to re-read mutable table memory to learn how long the
/// chain was.
struct ACPIAArch64PSCILocation: Equatable, Sendable {
  let fadtAddress: UInt64
  let fadtBytes: UInt64
  let xsdtEntryIndex: Int
  let rsdpAddress: UInt64
  let xsdtAddress: UInt64
  let xsdtBytes: UInt64
}

/// The complete root chain is revalidated at the point of use with the
/// same rigor processor discovery applies — both RSDP checksum forms, the
/// XSDT checksum over exactly its declared bytes and the refusal of any
/// entry outside the caller's pinned window — because bytes located
/// earlier are not evidence for this reading. Exactly one checksum-valid
/// fixed table is required; its ARM boot architecture flags must declare
/// PSCI compliance with the SMC conduit and carry zero reserved bits.
/// Validation writes nothing and changes no machine state.
@_semantics("tarwin.context.any")
func locateACPIAArch64PSCI<S: ByteSource>(
  _ source: S, rsdp: UInt64
) -> Result<ACPIAArch64PSCILocation, AArch64PSCIACPIFailure> {
  func firmware(_ failure: ACPIFirmwareDiscoveryFailure)
    -> Result<ACPIAArch64PSCILocation, AArch64PSCIACPIFailure>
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

  var fadtAddress: UInt64?
  var fadtEntryIndex = 0
  var position: UInt64 = ACPIFirmwareTableLayout.sdtHeaderBytes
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
    if signature == ACPIAArch64PSCIConstants.fadtSignature {
      guard fadtAddress == nil else {
        return .failure(.duplicateFADT(entryIndex: entryIndex))
      }
      fadtAddress = entry
      fadtEntryIndex = entryIndex
    }
    position += 8
    entryIndex += 1
  }
  guard let fadtAddress else { return .failure(.missingFADT) }
  guard acpiAvailable(source, at: fadtAddress, bytes: ACPIFirmwareTableLayout.sdtHeaderBytes)
  else {
    return .failure(.fadtTruncated(
      length: 0, availableBytes: source.byteCount() - min(fadtAddress, source.byteCount())))
  }
  let fadt = WindowedSource(source: source, base: fadtAddress)
  let fadtLength = UInt32(truncatingIfNeeded: little(fadt, at: 4, bytes: 4))
  guard UInt64(fadtLength) >= ACPIAArch64PSCIConstants.fadtMinimumBytes else {
    return .failure(.fadtHeaderTooSmall(length: fadtLength))
  }
  let availableFADTBytes = source.byteCount() - fadtAddress
  guard UInt64(fadtLength) <= availableFADTBytes else {
    return .failure(.fadtTruncated(length: fadtLength, availableBytes: availableFADTBytes))
  }
  guard acpiChecksumValid(fadt, bytes: UInt64(fadtLength)) else {
    return .failure(.fadtChecksumMismatch)
  }

  let flags = UInt16(truncatingIfNeeded: little(
    fadt, at: ACPIAArch64PSCIConstants.armBootArchitectureOffset, bytes: 2))
  let reserved = flags & ~(ACPIAArch64PSCIConstants.psciCompliantBit
    | ACPIAArch64PSCIConstants.psciUseHVCBit)
  guard reserved == 0 else {
    return .failure(.nonzeroARMBootArchitectureReserved(bits: reserved))
  }
  guard flags & ACPIAArch64PSCIConstants.psciCompliantBit != 0 else {
    return .failure(.psciNotCompliant)
  }
  guard flags & ACPIAArch64PSCIConstants.psciUseHVCBit == 0 else {
    return .failure(.psciConduitNotSMC)
  }
  return .success(ACPIAArch64PSCILocation(
    fadtAddress: fadtAddress, fadtBytes: UInt64(fadtLength),
    xsdtEntryIndex: fadtEntryIndex, rsdpAddress: rsdp,
    xsdtAddress: xsdtPointer, xsdtBytes: UInt64(xsdtLength)))
}

/// Locate and admit aarch64's PSCI mechanism through the fixed ACPI table,
/// keeping only the mechanism answer. This is the compatibility surface for
/// callers that do not bind memory ownership; the early-boot composition
/// uses the locating form above so the complete checksum-covered chain can
/// be proven against the immutable handoff memory map before the mechanism
/// artifact exists.
@_semantics("tarwin.context.any")
public func admitACPIAArch64PSCI<S: ByteSource>(
  _ source: S, rsdp: UInt64
) -> Result<Void, AArch64PSCIACPIFailure> {
  switch locateACPIAArch64PSCI(source, rsdp: rsdp) {
  case .success: return .success(())
  case .failure(let failure): return .failure(failure)
  }
}
