public enum EventStatus {
  case ok, invalidHandle, wrongType, denied, invalidMask, peerClosed, limit, badState
}

public struct EventNames {
  public let status: EventStatus
  public let first, second: UInt64
  @_semantics("tarwin.context.any")
  fileprivate init(_ status: EventStatus, _ first: UInt64 = 0, _ second: UInt64 = 0) {
    self.status = status
    self.first = first
    self.second = second
  }
}

/// One registry record per standalone event or linked pair. Serialize publication,
/// signalling and endpoint destruction under its lock. Keep both headers mapped
/// until the pair is retired and read epochs drain, without a cross-reference
/// between the two objects that would keep either end alive.
@safe
public struct EventEndpoints: ~Copyable {
  public static var writableSignals: UInt32 {
    @_semantics("tarwin.context.any") get {
      TarwinObjectSignals.manuallySignalableMask(kind: TarwinKind.event)
    }
  }
  public static var initialRights: UInt64 {
    @_semantics("tarwin.context.any") get {
      TarwinObjectRights.defaultCreatedRights(
        kind: TarwinKind.event, nodeFilesystemRightsAllowed: false)
    }
  }
  private let first: UnsafePointer<ObjectHeader>, second: UnsafePointer<ObjectHeader>?
  // KOID copies let the registry act on the exact last-handle transition even
  // when the closing table has already dropped the final object reference.
  private let firstKoid: UInt64, secondKoid: UInt64?
  private var published = false, firstClosed = false, secondClosed = false
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic. The two addresses themselves are compared and handed on, never
  // offset.
  public var paired: Bool {
    @_semantics("tarwin.context.any") get { unsafe second != nil }
  }

  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic. The two addresses themselves are compared and handed on, never
  // offset.
  @_semantics("tarwin.context.any")
  public init?(first: UnsafePointer<ObjectHeader>, second: UnsafePointer<ObjectHeader>? = nil) {
    let type = unsafe second == nil ? TarwinKind.event : TarwinKind.eventPair
    guard unsafe first.pointee.kind == type, unsafe first.pointee.maximumRights == Self.initialRights else {
      return nil
    }
    if let second = unsafe second {
      guard unsafe second != first, unsafe second.pointee.kind == type,
        unsafe second.pointee.ownerJob == first.pointee.ownerJob,
        unsafe second.pointee.maximumRights == Self.initialRights
      else { return nil }
    }
    unsafe self.first = first
    unsafe self.second = second
    self.firstKoid = unsafe first.pointee.koid
    self.secondKoid = unsafe second?.pointee.koid
  }

  /// Both creator references are still owned by the allocating registry.
  /// On success it releases them after publishing the record; on failure
  /// it recycles the unpublished storage. Hold the caller's table lock.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic. The two addresses themselves are compared and handed on, never
  // offset.
  @_semantics("tarwin.context.any")
  public mutating func publish(initial: UInt32, in table: inout HandleTable) -> EventNames {
    guard !published else { return EventNames(.badState) }
    guard initial & ~Self.writableSignals == 0, unsafe second == nil || initial == 0 else {
      return EventNames(.invalidMask)
    }
    guard table.freeCount >= (paired ? 2 : 1) else { return EventNames(.limit) }
    guard unsafe first.pointee.retainIfLive() else { return EventNames(.badState) }
    if let second = unsafe second, unsafe !second.pointee.retainIfLive() {
      _ = unsafe first.pointee.release()
      return EventNames(.badState)
    }
    // Reserve the closeable capability counts before publishing any signal or
    // name. Installation still has a total rollback below: publication never
    // depends on a kernel trap even if the capacity proof is defeated by a
    // composition error.
    guard unsafe first.pointee.retainHandle() else {
      _ = unsafe first.pointee.release()
      if let second = unsafe second { _ = unsafe second.pointee.release() }
      return EventNames(.limit)
    }
    if let second = unsafe second, unsafe !second.pointee.retainHandle() {
      _ = unsafe first.pointee.releaseHandle()
      _ = unsafe first.pointee.release()
      _ = unsafe second.pointee.release()
      return EventNames(.limit)
    }
    let firstSignals = unsafe first.pointee.signals
    let secondSignals = unsafe second?.pointee.signals ?? 0
    _ = unsafe first.pointee.updateSignals(clear: .max, set: initial)
    @_semantics("tarwin.context.any")
    func restoreSignals() {
      _ = unsafe first.pointee.updateSignals(clear: .max, set: firstSignals)
      if let second = unsafe second {
        _ = unsafe second.pointee.updateSignals(clear: .max, set: secondSignals)
      }
    }
    let a: UInt64
    switch unsafe table.installMoved(ObjectGrant.movedHandle(header: first, rights: Self.initialRights)) {
    case .installed(let name):
      a = name
    case .limit(let returned):
      unsafe returned.drop { _ in }
      restoreSignals()
      return EventNames(.limit)
    }
    let b: UInt64
    if let second = unsafe second {
      _ = unsafe second.pointee.updateSignals(clear: .max, set: 0)
      switch unsafe table.installMoved(ObjectGrant.movedHandle(header: second, rights: Self.initialRights)) {
      case .installed(let name):
        b = name
      case .limit(let returned):
        unsafe returned.drop { _ in }
        // The first name never escaped this locked publication operation, so
        // closing it here is removal of reserved state, not a user-visible
        // close transition. The record still owns its creator references,
        // making destruction through this rollback impossible.
        _ = unsafe table.closeDetailed(a, retire: { _ in })
        restoreSignals()
        return EventNames(.limit)
      }
    } else {
      b = 0
    }
    published = true
    return EventNames(.ok, a, b)
  }

  /// Resolve the actual header even when a candidate registry entry was
  /// cached. The locked caller table owns the reference through notify.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic. The two addresses themselves are compared and handed on, never
  // offset.
  @_semantics("tarwin.context.any")
  public func signal(
    name: UInt64, set: UInt32, clear: UInt32, in table: borrowing HandleTable,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> EventStatus {
    switch table.reader.pinWithinEpoch(name, kind: 0, need: 0) {
    case .accessDenied: return .denied
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .found(let grant):
      let h = unsafe grant.header
      let rights = grant.rights
      // The registry's creator reference makes destruction through this pin
      // impossible. Keep the drop total without turning that invariant into a
      // kernel trap on a corruption path.
      unsafe grant.drop { _ in }
      guard unsafe h.pointee.kind == TarwinKind.event || h.pointee.kind == TarwinKind.eventPair else {
        return .wrongType
      }
      guard published, unsafe h == first || h == second else { return .invalidHandle }
      guard rights & TarwinRights.signal != 0 else { return .denied }
      guard TarwinObjectSignals.signalUpdateValid(
        kind: unsafe h.pointee.kind, set: set, clear: clear)
      else { return .invalidMask }
      guard unsafe h == first ? !firstClosed : !secondClosed else { return .invalidHandle }
      let target = unsafe h == first ? second ?? first : first
      guard unsafe !(target == first ? firstClosed : secondClosed), unsafe !target.pointee.released else {
        return .peerClosed
      }
      let old = unsafe target.pointee.signals
      if unsafe target.pointee.updateSignals(clear: clear, set: set) != old { unsafe notify(target) }
      return .ok
    }
  }

  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic. The two addresses themselves are compared and handed on, never
  // offset.
  @_semantics("tarwin.context.any")
  private mutating func closeEnd(
    _ firstEnd: Bool, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    let survivor: UnsafePointer<ObjectHeader>?
    if firstEnd && !firstClosed {
      firstClosed = true
      unsafe survivor = secondClosed ? nil : second
    } else if !firstEnd && !secondClosed {
      secondClosed = true
      unsafe survivor = firstClosed ? nil : first
    } else {
      return
    }
    if let survivor = unsafe survivor, unsafe !survivor.pointee.released {
      _ = unsafe survivor.pointee.updateSignals(clear: 0, set: TarwinSignal.peerClosed)
      unsafe notify(survivor)
    }
  }

  /// The normative peer-close transition: the last closeable handle to this
  /// endpoint has disappeared from every process table and in-transit transfer.
  /// This is deliberately earlier than object destruction; kernel references,
  /// in-flight operations and read epochs may keep the closed object's storage
  /// live without keeping the endpoint open. True means this record owns koid.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic. The two addresses themselves are compared and handed on, never
  // offset.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func lastHandleClosed(
    koid: UInt64, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    guard published else { return false }
    if koid == firstKoid {
      unsafe closeEnd(true, notify: notify)
      return true
    }
    if koid == secondKoid {
      unsafe closeEnd(false, notify: notify)
      return true
    }
    return false
  }

  /// Final endpoint destruction. Destruction after an already reported last
  /// handle close changes no peer state; destruction without that report is a
  /// conservative fallback so a registry integration cannot lose the close.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic. The two addresses themselves are compared and handed on, never
  // offset.
  @_semantics("tarwin.context.any")
  public mutating func destroy(
    _ h: UnsafePointer<ObjectHeader>, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    guard published, unsafe h == first || h == second, unsafe h.pointee.released else { return }
    unsafe closeEnd(h == first, notify: notify)
  }
}
