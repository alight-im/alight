import KCore

/// The exact reason the x64 ACPI multiprocessor-wakeup mailbox cannot become
/// boot evidence. The mechanism selection of IM-056 is exact: the MADT's
/// admitted mailbox may be used only when one Appendix A.1 acpiNVS memory-map
/// entry covers its whole page and its command word is Noop before first
/// use; every other shape is terminal refusal evidence rather than a reason
/// to guess at firmware intent.
public enum X64WakeupMailboxBindingFailure: Error, Equatable {
  /// The pinned map bytes no longer carry the exact descriptor stream the
  /// handoff admission validated. A malformed walk here is mutation evidence,
  /// never a second opinion about the machine's memory.
  case malformedMemoryMap(entryIndex: Int)
  case incompleteMemoryMap
  /// The pinned map bytes end before the descriptor stream the handoff
  /// published. The count is immutable admission evidence, so short bytes
  /// are caller substitution or corruption, never a smaller machine.
  case truncatedMemoryMap(requiredBytes: UInt64, providedBytes: UInt64)
  /// No memory-map entry covers the first byte of the mailbox page. Memory
  /// the map does not own cannot become a firmware doorbell.
  case mailboxBaseUncovered
  /// The single entry covering the mailbox base is not acpiNVS. The map
  /// kind is the only ownership evidence the boot chain carries, and ACPI
  /// requires the mailbox to live in memory firmware keeps.
  case mailboxCoverageNotNVS(kind: UInt32)
  /// The acpiNVS entry covering the mailbox base ends inside the 4 KiB
  /// mailbox page. IM-056 requires one entry covering the whole page;
  /// fragmented coverage is not the ownership shape ACPI describes.
  case fragmentedMailboxCoverage(entryEnd: UInt64, mailboxEnd: UInt64)
  /// The command word's two bytes are not inside the caller-pinned physical
  /// window. Validation that reads memory the caller never pinned is no
  /// validation.
  case mailboxCommandUnpinned
  /// The command word before first use is not Noop. A nonzero command means
  /// firmware or another actor already owns a transaction in this mailbox,
  /// and ACPI has no cancellation for disturbing it.
  case mailboxCommandNotNoop(command: UInt16)
}

/// The bound x64 multiprocessor-wakeup mailbox: the MADT's admitted
/// mechanism proven to live wholly inside one acpiNVS memory-map entry with
/// a Noop command word before first use. This object is evidence only; the
/// composition that owns the firmware mapping performs the architectural
/// write, release ordering and bounded acknowledgment poll.
public struct X64WakeupMailboxBinding: Equatable, Sendable {
  /// The admitted MADT multiprocessor-wakeup mailbox descriptor: its
  /// physical page address and the mailbox shape proven at admission.
  public let mailbox: ACPIMultiprocessorWakeupMailbox

  private init(mailbox: ACPIMultiprocessorWakeupMailbox) {
    self.mailbox = mailbox
  }

  /// Admit the mailbox as boot evidence against the immutable handoff memory
  /// map and caller-pinned physical memory. `map` is the same pinned map
  /// bytes handoff admission validated, indexed from its first descriptor;
  /// `source` is stable caller-pinned memory indexed by physical address and
  /// is consulted only for the two command bytes of the mailbox page.
  /// Validation changes no state and writes nothing.
  @_semantics("tarwin.context.any")
  @unsafe public static func admit<S: ByteSource>(
    mailbox: ACPIMultiprocessorWakeupMailbox,
    map: UnsafeRawBufferPointer, mapCount: UInt64,
    source: S
  ) -> Result<Self, X64WakeupMailboxBindingFailure> {
    let base = mailbox.mailboxAddress
    let pageBytes = ACPIMultiprocessorWakeupMailbox.mailboxBytes
    // The mailbox admission already proved the page-aligned nonzero address
    // inside its own pinned window; the binding nevertheless never trusts
    // arithmetic it has not checked in this window's terms.
    guard base <= UInt64.max - (pageBytes - 1) else { return .failure(.mailboxBaseUncovered) }
    let mailboxEnd = base + pageBytes

    guard mapCount <= UInt64(map.count) / 32 else {
      return .failure(
        .truncatedMemoryMap(
          requiredBytes: mapCount <= UInt64.max / 32 ? mapCount * 32 : 0,
          providedBytes: UInt64(map.count)))
    }
    var cursor = beginMemoryMap(mapCount, available: UInt64(map.count))
    var covering: (base: UInt64, end: UInt64, kind: UInt32)?
    for index in 0..<Int(mapCount) {
      func word(_ offset: Int) -> UInt64 {
        UInt64(
          littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + offset, as: UInt64.self))
      }
      let entryBase = word(0)
      let entryLength = word(8)
      let flags = word(16)
      guard acceptRegion(
        &cursor, base: entryBase, length: entryLength, typeAndAttributes: flags,
        reserved: word(24))
      else { return .failure(.malformedMemoryMap(entryIndex: index)) }
      if covering == nil, entryLength != 0, base >= entryBase,
        base - entryBase < entryLength
      {
        covering = (entryBase, entryBase + entryLength, UInt32(truncatingIfNeeded: flags))
      }
    }
    guard completeMemoryMap(cursor) else { return .failure(.incompleteMemoryMap) }

    guard let entry = covering else { return .failure(.mailboxBaseUncovered) }
    // The wrong ownership kind is terminal wherever the entry ends: memory
    // that is not acpiNVS is never the mailbox's backing, fragmented or not.
    guard entry.kind == 5 else { return .failure(.mailboxCoverageNotNVS(kind: entry.kind)) }
    guard entry.end >= mailboxEnd else {
      return .failure(.fragmentedMailboxCoverage(entryEnd: entry.end, mailboxEnd: mailboxEnd))
    }

    // First-use evidence: the command word must be Noop. Both bytes must be
    // inside the pinned window; a command that cannot be read cannot be
    // proven quiescent.
    guard base + 1 < source.byteCount() else { return .failure(.mailboxCommandUnpinned) }
    let command = UInt16(source.byteAt(base)) | UInt16(source.byteAt(base + 1)) << 8
    guard command == 0 else { return .failure(.mailboxCommandNotNoop(command: command)) }
    return .success(Self(mailbox: mailbox))
  }
}
