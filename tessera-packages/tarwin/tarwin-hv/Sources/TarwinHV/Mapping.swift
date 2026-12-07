import TarwinMM

public enum ExtentPhase: Equatable, Sendable { case empty, mapped, detached, invalidated, quarantinedMapped }

/// Progress of one asynchronous backing-extent retirement.
public enum GuestExtentRetireProgress: Equatable, Sendable {
  /// Detach and every required CPU invalidation completed; the pin has been released.
  case complete
  /// A shootdown ticket is in flight. Poll `retireAsync` again; the backing remains quarantined.
  case pending
  /// The shared shootdown coordinator is busy with another interval.
  case busy
  /// The extent or shootdown arguments are malformed.
  case invalid
  /// Architecture detachment/invalidation failed or completion evidence was lost.
  /// The backing remains quarantined; only a retry whose evidence is exact may continue.
  case failed
}

public struct GuestExtent {
  public internal(set) var phase: ExtentPhase = .empty
  public internal(set) var start: UInt64 = 0
  public internal(set) var size: UInt64 = 0
  public internal(set) var pin: UInt64 = 0
  public private(set) var guestPermissions: UInt64 = 0
  public private(set) var writeTrapped = false
  /// Odd tarwin-mm shootdown ticket whose completion this extent awaits, or
  /// zero when no asynchronous shootdown is in flight. Tickets are odd and
  /// nonzero by coordinator construction.
  public private(set) var shootdownTicket: UInt64 = 0

  public init() {}

  // Under the VM address-space writer lock, with a reserved nonoverlapping interval.
  // install is all-or-nothing; pin/unpin own the backing object across shootdown.
  public mutating func map(
    _ guest: UInt64, _ offset: UInt64, _ length: UInt64, _ guestLimit: UInt64,
    _ objectSize: UInt64, _ page: UInt64, _ permissions: UInt64, _ rights: UInt64,
    _ pinMemory: (UInt64, UInt64) -> UInt64, _ install: (UInt64, UInt64, UInt64, UInt64) -> Bool,
    _ unpin: (UInt64) -> Void
  ) -> Bool {
    if phase != .empty
      || !validMapping(guest, offset, length, guestLimit, objectSize, page, permissions, rights)
    {
      return false
    }
    let token = pinMemory(offset, length)
    if token == 0 { return false }
    if !install(guest, length, token, permissions) {
      unpin(token)
      return false
    }
    start = guest
    size = length
    pin = token
    guestPermissions = permissions
    writeTrapped = false
    phase = .mapped
    return true
  }

  // The original guest grant, not just the backing object's rights, must allow
  // RW/NX. Stop every walker and exclude DMA throughout this transition. Both
  // invalidations must finish on all relevant CPUs before the VM can resume.
  public mutating func trapWrites(
    _ enabled: Bool, detach: (UInt64, UInt64) -> Bool, invalidate: (UInt64, UInt64) -> Bool,
    install: (UInt64, UInt64, UInt64, UInt64) -> Bool
  ) -> Bool {
    guard phase == .mapped, guestPermissions == 3 else { return false }
    if enabled == writeTrapped { return true }
    guard detach(start, size) else { return false }
    phase = .detached
    guard invalidate(start, size), install(start, size, pin, enabled ? 1 : 3) else { return false }
    phase = .quarantinedMapped
    guard invalidate(start, size) else { return false }
    phase = .mapped
    writeTrapped = enabled
    return true
  }

  /// Asynchronous retirement over tarwin-mm's ticketed all-CPU shootdown.
  /// `detach` runs only for a still-published mapping; `begin` and
  /// `completion` are the exact residency-targeted operations of the machine's
  /// `MemoryTranslationRevocation` composition. A pending ticket is stored in
  /// the extent itself, so a later poll cannot accidentally retire against a
  /// different shootdown or re-detach the interval. Backing is unpinned only
  /// after the coordinator reports completion of that same ticket.
  ///
  /// The caller holds the VM address-space writer lock and keeps every walker
  /// stopped or serialized exactly as for `retire`. CPU-residency narrowing is
  /// inside the supplied closures; this lifecycle never treats IPI delivery as
  /// invalidation completion.
  public mutating func retireAsync(
    detach: (UInt64, UInt64) -> Bool,
    begin: (UInt64, UInt64) -> TranslationShootdownStart,
    completion: () -> TranslationShootdownCompletion,
    unpin: (UInt64) -> Void
  ) -> GuestExtentRetireProgress {
    if phase == .empty { return .invalid }
    if phase == .mapped || phase == .quarantinedMapped {
      guard detach(start, size) else { return .failed }
      phase = .detached
    }
    if phase == .detached {
      if shootdownTicket == 0 {
        switch begin(start, size) {
        case .complete:
          phase = .invalidated
        case .pending(let ticket):
          shootdownTicket = ticket
          return .pending
        case .busy:
          return .busy
        case .invalid:
          return .invalid
        case .failed:
          return .failed
        }
      } else {
        switch completion() {
        case .complete(let ticket) where ticket == shootdownTicket:
          shootdownTicket = 0
          phase = .invalidated
        case .pending(let ticket) where ticket == shootdownTicket:
          return .pending
        case .idle, .complete, .pending:
          // Losing or mismatched completion evidence can never authorize
          // reuse. Keep the ticket so the pin remains quarantined instead of
          // beginning a second shootdown against unknown hardware state.
          return .failed
        }
      }
    }
    guard phase == .invalidated else { return .failed }
    unpin(pin)
    pin = 0
    size = 0
    guestPermissions = 0
    writeTrapped = false
    phase = .empty
    return .complete
  }

  // Failed shootdown leaves the interval quarantined; a retry never re-detaches.
  public mutating func retire(
    _ detach: (UInt64, UInt64) -> Bool,
    _ shootdown: (UInt64, UInt64) -> Bool, _ unpin: (UInt64) -> Void
  ) -> Bool {
    if phase == .empty { return false }
    if phase == .mapped || phase == .quarantinedMapped {
      if !detach(start, size) { return false }
      phase = .detached
    }
    if phase == .detached {
      if !shootdown(start, size) { return false }
      phase = .invalidated
    }
    unpin(pin)
    pin = 0
    size = 0
    guestPermissions = 0
    writeTrapped = false
    phase = .empty
    return true
  }
}
