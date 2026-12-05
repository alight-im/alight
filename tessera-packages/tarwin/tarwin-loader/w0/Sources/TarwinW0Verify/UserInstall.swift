import TarwinLoader

private func userInstallExtent(_ base: UnsafeRawPointer?, _ count: Int) -> Range<UInt>? {
  guard count >= 0 else { return nil }
  if count == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(count) <= UInt.max - start else { return nil }
  return start..<(start + UInt(count))
}

private func userInstallDisjoint(
  _ left: UnsafeRawBufferPointer, _ right: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let input = userInstallExtent(left.baseAddress, left.count),
    let memory = userInstallExtent(right.baseAddress, right.count)
  else { return false }
  return !input.overlaps(memory)
}

private func userInstallDisjointMemory(
  _ left: UnsafeMutableRawBufferPointer, _ right: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let a = userInstallExtent(left.baseAddress, left.count),
    let b = userInstallExtent(right.baseAddress, right.count)
  else { return false }
  return !a.overlaps(b)
}

extension W1BootSet {
  /// Stage the authenticated W1 user pair into its two exclusive image
  /// reservations and install the one eager LibTessera import.
  ///
  /// `processMemory` and `libraryMemory` are linear private backing for the
  /// exact reservations of `plan`, indexed by image RVA. They must be
  /// disjoint from each other and from both immutable signed ELF members.
  /// Every plan, geometry, overlap, slot and target check completes before
  /// the first write; false leaves both reservations unchanged. On AArch64
  /// `signer` signs the final target once with the process IA key and the
  /// plan's storage modifier. On x64 and RV64 the import is the raw target
  /// address and the signer is not invoked.
  ///
  /// This is still not execution authority: the caller owns page-table
  /// installation, executable page authentication, CFI enablement, RELRO
  /// sealing, cache maintenance and the thread-entry handoff. The returned
  /// memory is private and unpublished until those steps succeed.
  public func installUserImages<S: StoragePointerSigner>(
    plan: W1AddressPlan,
    processMemory: UnsafeMutableRawBufferPointer,
    libraryMemory: UnsafeMutableRawBufferPointer,
    signer: inout S
  ) -> Bool {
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
      process.layout.reservationBytes <= UInt64(Int.max),
      library.layout.reservationBytes <= UInt64(Int.max),
      processMemory.count == Int(process.layout.reservationBytes),
      libraryMemory.count == Int(library.layout.reservationBytes),
      plan.processReservation.range.upperBound - plan.processReservation.range.lowerBound
        == UInt64(processMemory.count),
      plan.libraryReservation.range.upperBound - plan.libraryReservation.range.lowerBound
        == UInt64(libraryMemory.count),
      plan.processEntry == processEntry.partialValue,
      plan.libraryCode.lowerBound == libraryCodeLower.partialValue,
      plan.libraryCode.upperBound == libraryCodeUpper.partialValue,
      plan.slotAddress == slotAddress.partialValue,
      plan.targetAddress == targetAddress.partialValue,
      plan.slotFormat == W1SlotFormat.select(machine: machine, slot: plan.slotAddress, tag: binding.typeTag),
      library.layout.code.contains(binding.entryRVA),
      binding.slotRVA & 7 == 0,
      binding.slotRVA <= UInt64.max - 8,
      binding.slotRVA + 8 <= UInt64(processMemory.count),
      let relro = process.layout.relroBytes,
      relro.contains(binding.slotRVA), relro.upperBound - binding.slotRVA >= 8,
      plan.slotAddress <= UInt64.max - 8,
      plan.sealReadOnly.contains(plan.slotAddress),
      plan.slotAddress + 8 <= plan.sealReadOnly.upperBound,
      userInstallDisjoint(process.bytes, processMemory),
      userInstallDisjoint(process.bytes, libraryMemory),
      userInstallDisjoint(library.bytes, processMemory),
      userInstallDisjoint(library.bytes, libraryMemory),
      userInstallDisjointMemory(processMemory, libraryMemory),
      TarwinLoader.validateImageSegmentInstallation(
        process.layout.image, file: process.bytes, memory: processMemory),
      TarwinLoader.validateImageSegmentInstallation(
        library.layout.image, file: library.bytes, memory: libraryMemory)
    else { return false }

    // Obtain the final pointer word before touching either reservation. A
    // signing failure is therefore an exact pre-write refusal as well.
    let stored: UInt64
    switch plan.slotFormat {
    case .armProcessIA(let modifier):
      guard let signed = signer.sign(target: plan.targetAddress, modifier: modifier) else {
        return false
      }
      stored = signed
    case .x64IBT, .rv64LPAD:
      stored = plan.targetAddress
    }

    // Both segment installations were completely validated above. With the
    // pinned immutable inputs and exclusive memory required by this API the
    // deterministic operations therefore cannot start and then fail.
    guard
      TarwinLoader.installImageSegments(
        process.layout.image, file: process.bytes, memory: processMemory),
      TarwinLoader.installImageSegments(
        library.layout.image, file: library.bytes, memory: libraryMemory)
    else { return false }

    let slot = Int(binding.slotRVA)
    for index in 0..<8 {
      processMemory[slot + index] = UInt8(truncatingIfNeeded: stored >> UInt64(index * 8))
    }
    return true
  }
}
