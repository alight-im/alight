import TarwinArchHostedMachine
import TarwinMM

// The invalidation half of a user address space's table memory on the
// hosted machine (Tarwin sections 13.1 and 18.3), paired with the
// architecture-owned invalidators in `tarwin-mm/ports`. `HostedTranslationUnit`
// already models the machine-wide completion rule: a broadcast invalidation
// has ended every hosted CPU access in flight when it returns. This adapter
// only chooses the smallest machine operation that can honestly cover the
// edit.

/// `TranslationInvalidator` of one address space on a `HostedTranslationUnit`.
///
/// An exactly representable, nonzero, page-aligned range is invalidated by
/// range. An unaligned range, a range whose end wraps, a range the hosted
/// user address representation cannot contain, or any failure of the range
/// form widens once to the whole address-space identifier. Widening removes
/// more than was requested, never less, matching the fallback rule of the
/// aarch64, x64 and rv64 validation ports.
///
/// The hosted cache does not keep a separate table-entry cache: table entries
/// and leaves are cached as translations of their resulting pages. The
/// `tables` bit therefore asks for no additional operation here. A unit made
/// without broadcast invalidation uses the hosted machine's remote-call
/// interrupt, waiting until every online CPU has run its local invalidation;
/// offline, stopped and suspend-parked CPUs execute nothing the invalidation
/// can affect, exactly as the machine's remote-call contract states. When no
/// broadcast or remote completion is possible the fallback marks `intact`
/// false rather than pretending a local flush reached other CPUs. As on the
/// hardware ports, once `intact` is false the address space must not run
/// further because what its CPUs may still hold is unknown.
public struct HostedUserInvalidator: TranslationInvalidator {
  /// The hosted translation hardware whose per-CPU caches are invalidated.
  public let unit: HostedTranslationUnit
  /// The address-space identifier whose translations are removed.
  public let identifier: UInt16
  /// False once no machine operation could complete even the widened
  /// invalidation. The value deliberately never becomes true again.
  public private(set) var intact = true

  /// Make the invalidator for one identifier of `unit`; nil when the
  /// identifier is outside the unit's configured width.
  public init?(unit: HostedTranslationUnit, identifier: UInt16) {
    guard Int(identifier) < unit.identifierCount else { return nil }
    self.unit = unit
    self.identifier = identifier
  }

  /// The exact page form of `[base, base + size)`, or nil when widening is
  /// required. This is arithmetic only; the hosted unit remains the authority
  /// for whether the resulting range lies in its user address space.
  private func exactRange(base: UInt64, size: UInt64) -> (address: UInt64, pageCount: Int)? {
    let pageBytes = UInt64(unit.pageBytes)
    guard pageBytes != 0, base & (pageBytes - 1) == 0, size & (pageBytes - 1) == 0 else {
      return nil
    }
    let pages = size / pageBytes
    guard pages != 0, pages <= UInt64(Int.max) else { return nil }
    let (end, overflow) = base.addingReportingOverflow(size)
    let userLimit = UInt64(HostedAddressSpace.userLimit)
    // The machine's exact forms reject a range crossing the user limit. Such
    // a range is not merely empty outside it: its inside half still needs
    // removal, so only the whole identifier can honestly cover it.
    guard !overflow, end > base, base < userLimit, size <= userLimit - base else { return nil }
    return (base, Int(pages))
  }

  /// Complete one exact invalidation on every hosted CPU that can execute.
  /// Broadcast hardware is one machine operation. Without it the machine's
  /// remote-call interrupt performs the same local operation everywhere and
  /// the wait makes completion exact before the caller can reuse the frames.
  private func invalidateEverywhere(address: UInt64, pageCount: Int?) -> Bool {
    if let pageCount,
      unit.invalidateBroadcast(identifier: identifier, address: address, pageCount: pageCount)
    {
      return true
    }
    if pageCount == nil, unit.invalidateBroadcast(identifier: identifier) { return true }

    // A broadcastless unit still has the architecture's inter-processor
    // interrupt path. The initiating CPU must be a hosted CPU: otherwise no
    // local half exists and the wait cannot prove whole-machine completion.
    guard unit.machine.currentCPU != nil else { return false }
    let unit = self.unit
    let identifier = self.identifier
    if let pageCount {
      unit.machine.remoteCallAll(wait: true) { _ in
        _ = unit.invalidateLocal(identifier: identifier, address: address, pageCount: pageCount)
      }
    } else {
      unit.machine.remoteCallAll(wait: true) { _ in
        _ = unit.invalidateLocal(identifier: identifier)
      }
    }
    return true
  }

  /// Invalidate every cached translation of `[base, base + size)` in this
  /// address space from every hosted processor, returning only after that
  /// removal is complete. A zero size is no work. Anything the exact form
  /// cannot cover widens to the whole identifier; failure of that fallback
  /// is terminal evidence in `intact`.
  public mutating func invalidate(base: UInt64, size: UInt64, tables: Bool) {
    guard size != 0 else { return }
    if let range = exactRange(base: base, size: size),
      invalidateEverywhere(address: range.address, pageCount: range.pageCount)
    {
      return
    }
    // More than was asked, never less. A malformed or unrepresentable range
    // can only be covered by the whole identifier. If neither broadcast nor
    // the remote-call completion exists, the machine has not answered.
    if !invalidateEverywhere(address: 0, pageCount: nil) { intact = false }
  }
}
