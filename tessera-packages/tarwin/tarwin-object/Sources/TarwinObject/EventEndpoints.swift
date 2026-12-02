public enum EventStatus {
  case ok, invalidHandle, wrongType, denied, invalidMask, peerClosed, limit, badState
}

public struct EventNames {
  public let status: EventStatus
  public let first, second: UInt64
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
public struct EventEndpoints: ~Copyable {
  public static var writableSignals: UInt32 { TarwinSignal.userMask | TarwinSignal.signaled }
  public static var initialRights: UInt64 { TarwinRights.defaultCreated }
  private let first: UnsafePointer<ObjectHeader>, second: UnsafePointer<ObjectHeader>?
  // KOID copies let the registry act on the exact last-handle transition even
  // when the closing table has already dropped the final object reference.
  private let firstKoid: UInt64, secondKoid: UInt64?
  private var published = false, firstClosed = false, secondClosed = false
  public var paired: Bool { second != nil }

  public init?(first: UnsafePointer<ObjectHeader>, second: UnsafePointer<ObjectHeader>? = nil) {
    let type = second == nil ? TarwinKind.event : TarwinKind.eventPair
    guard first.pointee.kind == type, first.pointee.maximumRights == Self.initialRights else {
      return nil
    }
    if let second {
      guard second != first, second.pointee.kind == type,
        second.pointee.ownerJob == first.pointee.ownerJob,
        second.pointee.maximumRights == Self.initialRights
      else { return nil }
    }
    self.first = first
    self.second = second
    self.firstKoid = first.pointee.koid
    self.secondKoid = second?.pointee.koid
  }

  /// Both creator references are still owned by the allocating registry.
  /// On success it releases them after publishing the record; on failure
  /// it recycles the unpublished storage. Hold the caller's table lock.
  public mutating func publish(initial: UInt32, in table: inout HandleTable) -> EventNames {
    guard !published else { return EventNames(.badState) }
    guard initial & ~Self.writableSignals == 0, second == nil || initial == 0 else {
      return EventNames(.invalidMask)
    }
    guard table.freeCount >= (paired ? 2 : 1) else { return EventNames(.limit) }
    guard first.pointee.retainIfLive() else { return EventNames(.badState) }
    if let second, !second.pointee.retainIfLive() {
      _ = first.pointee.release()
      return EventNames(.badState)
    }
    // Reserve the closeable capability counts before publishing any signal or
    // name. Like the table-capacity preflight above, this makes publication
    // atomic instead of forcing a partially installed pair to be rolled back.
    guard first.pointee.retainHandle() else {
      _ = first.pointee.release()
      if let second { _ = second.pointee.release() }
      return EventNames(.limit)
    }
    if let second, !second.pointee.retainHandle() {
      _ = first.pointee.releaseHandle()
      _ = first.pointee.release()
      _ = second.pointee.release()
      return EventNames(.limit)
    }
    _ = first.pointee.updateSignals(clear: .max, set: initial)
    func install(_ h: UnsafePointer<ObjectHeader>, in table: inout HandleTable) -> UInt64 {
      switch table.installMoved(ObjectGrant.movedHandle(header: h, rights: Self.initialRights)) {
      case .installed(let name): return name
      case .limit: preconditionFailure("event publication lost reserved table capacity")
      }
    }
    let a = install(first, in: &table)
    let b: UInt64
    if let second {
      _ = second.pointee.updateSignals(clear: .max, set: 0)
      b = install(second, in: &table)
    } else {
      b = 0
    }
    published = true
    return EventNames(.ok, a, b)
  }

  /// Resolve the actual header even when a candidate registry entry was
  /// cached. The locked caller table owns the reference through notify.
  public func signal(
    name: UInt64, set: UInt32, clear: UInt32, in table: borrowing HandleTable,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> EventStatus {
    switch table.reader.pinWithinEpoch(name, kind: 0, need: 0) {
    case .accessDenied: return .denied
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .found(let grant):
      let h = grant.header
      let rights = grant.rights
      grant.drop { _ in preconditionFailure("lost locked event reference") }
      guard h.pointee.kind == TarwinKind.event || h.pointee.kind == TarwinKind.eventPair else {
        return .wrongType
      }
      guard published, h == first || h == second else { return .invalidHandle }
      guard rights & TarwinRights.signal != 0 else { return .denied }
      guard (set | clear) & ~Self.writableSignals == 0 else { return .invalidMask }
      guard h == first ? !firstClosed : !secondClosed else { return .invalidHandle }
      let target = h == first ? second ?? first : first
      guard !(target == first ? firstClosed : secondClosed), !target.pointee.released else {
        return .peerClosed
      }
      let old = target.pointee.signals
      if target.pointee.updateSignals(clear: clear, set: set) != old { notify(target) }
      return .ok
    }
  }

  private mutating func closeEnd(
    _ firstEnd: Bool, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    let survivor: UnsafePointer<ObjectHeader>?
    if firstEnd && !firstClosed {
      firstClosed = true
      survivor = secondClosed ? nil : second
    } else if !firstEnd && !secondClosed {
      secondClosed = true
      survivor = firstClosed ? nil : first
    } else {
      return
    }
    if let survivor, !survivor.pointee.released {
      _ = survivor.pointee.updateSignals(clear: 0, set: TarwinSignal.peerClosed)
      notify(survivor)
    }
  }

  /// The normative peer-close transition: the last closeable handle to this
  /// endpoint has disappeared from every process table and in-transit transfer.
  /// This is deliberately earlier than object destruction; kernel references,
  /// in-flight operations and read epochs may keep the closed object's storage
  /// live without keeping the endpoint open. True means this record owns koid.
  @discardableResult
  public mutating func lastHandleClosed(
    koid: UInt64, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    guard published else { return false }
    if koid == firstKoid {
      closeEnd(true, notify: notify)
      return true
    }
    if koid == secondKoid {
      closeEnd(false, notify: notify)
      return true
    }
    return false
  }

  /// Final endpoint destruction. Destruction after an already reported last
  /// handle close changes no peer state; destruction without that report is a
  /// conservative fallback so a registry integration cannot lose the close.
  public mutating func destroy(
    _ h: UnsafePointer<ObjectHeader>, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    guard published, h == first || h == second, h.pointee.released else { return }
    closeEnd(h == first, notify: notify)
  }
}
