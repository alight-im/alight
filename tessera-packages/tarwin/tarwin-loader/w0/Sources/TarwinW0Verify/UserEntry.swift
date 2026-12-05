import TarwinLoader

/// Typestate evidence that `measureInitForEntry` completed for one exact
/// authenticated W1 archive. Values cannot be constructed outside this
/// module: a handoff that asks for this proof cannot be composed from a
/// digest copied beside the log or from evidence of another boot set.
public struct W1InitMeasurementProof {
  let archiveSHA256: InlineArray<32, UInt8>

  init(archiveSHA256: InlineArray<32, UInt8>) {
    self.archiveSHA256 = archiveSHA256
  }
}

/// Why the restricted W1 loader will not produce the initial user-thread
/// entry facts. The order of the implementation's checks is the order of
/// these cases: measurement evidence, the placement proof's binding to this
/// pair, initializer support, the authenticated entry, protection evidence,
/// RELRO sealing, and the LibTessera system-call interval.
public enum W1InitialUserEntryRefusal: Equatable {
  /// The measurement proof was produced for another archive (or was forged
  /// inside the module in a test); this pair's init was not measured.
  case measurementMismatch
  /// The placement proof does not describe these exact authenticated images:
  /// wrong machine, reservation sizes, derived entry, code interval, import
  /// slot, target or slot format.
  case invalidPlan
  /// One of the restricted pair's images carries a `.tirinit` table. The W0
  /// intake has no initializer execution machine, so it does not enter such
  /// an image at all rather than skipping the initializers.
  case initializersUnsupported
  /// The init entry is not the fixed-tag aligned local landing pad of its
  /// authenticated immutable ELF.
  case invalidEntry
  /// The protection bytes are not independent exact one-byte-per-page
  /// evidence for init's reservation, contain unknown or writable-executable
  /// bits, or overlap the immutable images.
  case invalidProtectionEvidence
  /// In otherwise valid final protection evidence, the init entry page is not
  /// present, readable, executable and nonwritable.
  case entryNotExecutable
  /// A page of the writable-import extent is not present, readable and both
  /// nonwritable and nonexecutable in the final protection evidence.
  case relroNotSealed
  /// LibTessera does not have exactly one exact executable interval in its
  /// reservation, or it is not the interval the placement proof carries.
  case systemCallRangeUnavailable
}

/// The facts the thread machine needs for the first user thread. As in the
/// production loader, producing them is not entering user mode: the caller
/// still owns private-memory provenance, page-table installation, cache
/// maintenance, CFI enablement, process keys and the actual return to user.
public struct W1InitialUserEntry: Equatable {
  public let pc: UInt64
  public let bootstrapChannel: UInt64
  public let typeTag: UInt32
  public let systemCallRange: Range<UInt64>
}

public enum W1InitialUserEntryAdmission: Equatable {
  case admitted(W1InitialUserEntry)
  case refused(W1InitialUserEntryRefusal)
}

private func userEntryExtent(_ base: UnsafeRawPointer?, _ count: Int) -> Range<UInt>? {
  guard count >= 0 else { return nil }
  if count == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(count) <= UInt.max - start else { return nil }
  return start..<(start + UInt(count))
}

private func userEntryDisjoint(
  _ file: UnsafeRawBufferPointer, _ protections: UnsafeBufferPointer<UInt8>
) -> Bool {
  guard let input = userEntryExtent(file.baseAddress, file.count),
    let evidence = userEntryExtent(protections.baseAddress, protections.count)
  else { return false }
  return !input.overlaps(evidence)
}

private func userEntrySameArchive(
  _ proof: W1InitMeasurementProof, _ archiveSHA256: borrowing InlineArray<32, UInt8>
) -> Bool {
  var difference: UInt8 = 0
  for index in 0..<32 {
    difference |= proof.archiveSHA256[index] ^ archiveSHA256[index]
  }
  return difference == 0
}

extension W1BootSet {
  /// Admit the verified restricted user pair for its initial thread handoff.
  ///
  /// `measurement` must be the value returned by this same set's
  /// `measureInitForEntry`; copying a digest is not evidence. `plan` is the
  /// loader-issued placement proof of the pair. `processProtections` is
  /// kernel-owned final protection evidence for init's reservation exactly,
  /// one byte per page, independent of both immutable ELF files. The helper
  /// revalidates the entry against the authenticated bytes, requires the
  /// restricted pair to be initializer-free, proves the entry page RX and
  /// nonwritable, proves every writable-import page sealed read-only, and
  /// derives the exact LibTessera system-call interval at the placed base.
  ///
  /// A refusal is pure: nothing is written and no partial entry facts are
  /// produced. Admission still does not transfer control; it is only the
  /// exact input of the thread machine's suspended main-thread creation.
  public func admitInitialUserEntry(
    plan: W1AddressPlan,
    measurement: W1InitMeasurementProof,
    processProtections: UnsafeBufferPointer<UInt8>,
    bootstrapChannel: UInt64
  ) -> W1InitialUserEntryAdmission {
    guard userEntrySameArchive(measurement, archiveSHA256) else {
      return .refused(.measurementMismatch)
    }

    let page = TarwinLoader.imagePage(machine)
    let processEntry = plan.processReservation.range.lowerBound.addingReportingOverflow(
      process.layout.image.entry)
    let libraryCodeLower = plan.libraryReservation.range.lowerBound.addingReportingOverflow(
      library.layout.code.lowerBound)
    let libraryCodeUpper = plan.libraryReservation.range.lowerBound.addingReportingOverflow(
      library.layout.code.upperBound)
    let slotAddress = plan.processReservation.range.lowerBound.addingReportingOverflow(
      binding.slotRVA)
    let targetAddress = plan.libraryReservation.range.lowerBound.addingReportingOverflow(
      binding.entryRVA)
    guard page != 0, plan.machine == machine,
      !processEntry.overflow, !libraryCodeLower.overflow, !libraryCodeUpper.overflow,
      !slotAddress.overflow, !targetAddress.overflow,
      plan.processReservation.range.upperBound - plan.processReservation.range.lowerBound
        == process.layout.reservationBytes,
      plan.libraryReservation.range.upperBound - plan.libraryReservation.range.lowerBound
        == library.layout.reservationBytes,
      plan.processEntry == processEntry.partialValue,
      plan.libraryCode.lowerBound == libraryCodeLower.partialValue,
      plan.libraryCode.upperBound == libraryCodeUpper.partialValue,
      plan.slotAddress == slotAddress.partialValue,
      plan.targetAddress == targetAddress.partialValue,
      plan.slotFormat == W1SlotFormat.select(machine: machine, slot: plan.slotAddress, tag: binding.typeTag),
      library.layout.code.contains(binding.entryRVA),
      let relro = process.layout.relroBytes,
      binding.slotRVA & 7 == 0,
      relro.contains(binding.slotRVA), relro.upperBound - binding.slotRVA >= 8
    else { return .refused(.invalidPlan) }

    // The seal interval is part of the placement proof's binding to this
    // image, so prove its geometry before any later admission evidence is
    // interpreted. Its end is the RELRO end rounded up to the target page.
    let processBase = plan.processReservation.range.lowerBound
    let relroEnd = relro.upperBound.addingReportingOverflow(
      (page - relro.upperBound % page) % page)
    let sealLower = processBase.addingReportingOverflow(relro.lowerBound)
    let sealUpper = processBase.addingReportingOverflow(relroEnd.partialValue)
    guard !relroEnd.overflow, !sealLower.overflow, !sealUpper.overflow,
      plan.sealReadOnly.lowerBound == sealLower.partialValue,
      plan.sealReadOnly.upperBound == sealUpper.partialValue,
      plan.sealReadOnly.lowerBound >= processBase,
      plan.sealReadOnly.upperBound <= plan.processReservation.range.upperBound,
      !plan.sealReadOnly.isEmpty,
      (plan.sealReadOnly.lowerBound - processBase) % page == 0,
      (plan.sealReadOnly.upperBound - processBase) % page == 0
    else { return .refused(.invalidPlan) }

    // The restricted W0/W1 composition has no initializer machine. It may
    // therefore admit only an initializer-free pair; it must never skip a
    // table the image validly carries. Malformed initializer metadata is the
    // same refusal because authorization of the restricted subset is exact.
    guard
      let processInitializers = inspectImageInitializers(
        process.layout.image, file: process.bytes, machine: machine,
        context: .processMainThread),
      processInitializers.count == 0,
      let libraryInitializers = inspectImageInitializers(
        library.layout.image, file: library.bytes, machine: machine,
        context: .processMainThread),
      libraryInitializers.count == 0
    else { return .refused(.initializersUnsupported) }

    guard validUserProcessEntry(
      image: process.layout.image, file: process.bytes, machine: machine)
    else { return .refused(.invalidEntry) }

    guard process.layout.reservationBytes % page == 0,
      process.layout.reservationBytes / page <= UInt64(Int.max),
      processProtections.count == Int(process.layout.reservationBytes / page),
      userEntryDisjoint(process.bytes, processProtections),
      userEntryDisjoint(library.bytes, processProtections)
    else { return .refused(.invalidProtectionEvidence) }
    let writableExecutable = ImagePageProtection.write.rawValue | ImagePageProtection.execute.rawValue
    for byte in processProtections {
      guard byte & 0xf0 == 0, byte & writableExecutable != writableExecutable else {
        return .refused(.invalidProtectionEvidence)
      }
    }

    let entryPage = process.layout.image.entry / page
    guard entryPage < UInt64(processProtections.count) else {
      return .refused(.entryNotExecutable)
    }
    let entryProtection = ImagePageProtection(rawValue: processProtections[Int(entryPage)])
    guard entryProtection.contains(.present), entryProtection.contains(.read),
      entryProtection.contains(.execute), !entryProtection.contains(.write)
    else { return .refused(.entryNotExecutable) }

    // In this restricted pair the writable load exists only for the eager
    // import. Every page the placement proof says to seal must already be
    // read-only and nonexecutable in the final protection evidence.
    var sealPage = (plan.sealReadOnly.lowerBound - processBase) / page
    let sealEnd = (plan.sealReadOnly.upperBound - processBase) / page
    while sealPage < sealEnd {
      let protection = ImagePageProtection(rawValue: processProtections[Int(sealPage)])
      guard protection.contains(.present), protection.contains(.read),
        !protection.contains(.write), !protection.contains(.execute)
      else { return .refused(.relroNotSealed) }
      sealPage += 1
    }

    guard library.layout.reservationBytes <= UInt64(Int.max),
      let systemCallRange = libTesseraSystemCallRange(
        library.layout.image, file: library.bytes, machine: machine,
        imageBase: plan.libraryReservation.range.lowerBound,
        reservationBytes: Int(library.layout.reservationBytes)),
      systemCallRange == plan.libraryCode
    else { return .refused(.systemCallRangeUnavailable) }

    return .admitted(
      W1InitialUserEntry(
        pc: plan.processEntry, bootstrapChannel: bootstrapChannel,
        typeTag: TarwinProcessEntry.typeTag, systemCallRange: systemCallRange))
  }
}
