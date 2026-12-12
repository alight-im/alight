import TarwinMM
import TarwinMMVirt

/// The memory object space's answer to one platform memory-health
/// disposition (Tarwin section 18.5). The health monitor owns error counting
/// and physical retirement policy; this composition owns the object memory
/// that occupies the frame. Cases that do not require object-memory mutation
/// are echoed exactly so the platform owner can finish its own part of the
/// decision without guessing whether user backing was touched.
public enum KernelMemoryErrorDisposition: Equatable, Sendable {
  /// The physical page is not managed by the health monitor. The platform
  /// memory owner must route the error to whatever owns that physical range.
  case notManaged
  /// A corrected error was counted below the retirement threshold. Object
  /// memory remains unchanged and the frame remains in service.
  case counted
  /// The health monitor retired a page that was already free. Object memory
  /// had no resident backing to move or fail.
  case retiredFree
  /// A correctable report arrived for a page already poisoned by an
  /// uncorrectable report. No data-moving evacuation is permitted after the
  /// fatal edge because the bytes can no longer be trusted.
  case alreadyPoisoned
  /// The frame is kernel-owned, mixed-use or ownership-unknown memory. The
  /// platform owner must panic; the object memory composition did not mutate
  /// user backing in place of that decision.
  case kernelPanicRequired
  /// A correctable error in occupied user memory was answered by the
  /// object-space evacuation operation. The nested result is exact: only
  /// `.moved` means the old frame can be physically retired without a reuse
  /// race.
  case evacuation(ResidentFrameEvacuation)
  /// An uncorrectable error in user-only memory was answered by failing the
  /// logical backing, revoking consumers and terminating the exact mapping
  /// victims. The nested result is exact; `.alreadyRetired` suppresses a
  /// duplicate victim report for the same frame.
  case userRetirement(KernelMemoryErrorRetirement)
}

extension KernelMemorySpace {
  /// Apply the memory-object half of one platform memory-health disposition.
  ///
  /// `action` is the decision of the platform's memory-health monitor after
  /// it has accounted for the physical page (`MonitoredPageArena` for a
  /// single leaf, or the scalable inventory health accounting installed in
  /// `PerCPUBuddySet`). This operation is the consumer of that decision
  /// for memory owned as user backing: `.evacuate` performs the
  /// data-preserving correctable retirement path, while
  /// `.terminateUserMappings` performs the fail-closed uncorrectable path.
  /// The passive cases perform no object mutation and are returned as their
  /// corresponding `KernelMemoryErrorDisposition` case, so repeat reports,
  /// free pages and kernel-owned memory cannot accidentally fabricate user
  /// memory ownership.
  ///
  /// `frame` is the object-space frame slot and `physicalPage` the physical
  /// address of that same frame; the platform memory owner supplies both
  /// halves of the conversion. For `.terminateUserMappings`, `victims` must
  /// have one slot per address-space slot because exact uncorrectable-error
  /// victim collection cannot allocate; passive and correctable actions do
  /// not consume the storage. In a directed translation composition,
  /// `director` is the same pinned fault director used by publication; each
  /// evacuation or retirement revocation retires its reverse-index consumers
  /// inside this memory-owner operation. Revocation and termination callbacks
  /// have the same contracts as the two
  /// underlying operations: device invalidation happens before backing
  /// mutation, while process termination runs only after the memory lock has
  /// been released.
  ///
  /// Nil means the memory lock cannot be entered in the caller's context.
  /// Otherwise the nested evacuation or retirement result must be inspected:
  /// a refusal is never silently converted into physical retirement.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised; victim storage is the caller's for the whole operation. The
  // underlying operations answer for their own serialized memory and table
  // accesses.
  @_semantics("tarwin.context.sleepable")
  public func applyMemoryErrorDisposition<T: KernelAddressTranslations>(
    _ action: PageErrorAction,
    frame: Int, physicalPage: UInt64,
    victims: UnsafeMutableBufferPointer<UInt64>, translations: T,
    director: UnsafePointer<VirtFaultDirector>? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool,
    terminateVictim: (UInt64, UInt64) -> Bool
  ) -> KernelMemoryErrorDisposition? {
    switch action {
    case .notManaged:
      return .notManaged
    case .counted:
      return .counted
    case .retiredFree:
      return .retiredFree
    case .alreadyPoisoned:
      return .alreadyPoisoned
    case .kernelPanic:
      return .kernelPanicRequired
    case .evacuate:
      guard let moved = unsafe evacuateResidentFrameForRetirement(
        frame, translations: translations, director: director,
        invalidateDevice: invalidateDevice)
      else { return nil }
      return .evacuation(moved)
    case .terminateUserMappings:
      guard let retired = unsafe retireUncorrectableUserFrame(
        frame, physicalPage: physicalPage,
        victims: victims, translations: translations,
        director: director, invalidateDevice: invalidateDevice,
        terminateVictim: terminateVictim)
      else { return nil }
      return .userRetirement(retired)
    }
  }
}
