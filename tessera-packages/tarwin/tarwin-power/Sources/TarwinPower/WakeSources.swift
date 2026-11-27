public enum WakeSourceKind: Equatable {
  case interrupt
  case timer
  case networkPattern
  case policyChange
}

public struct WakeSource: Equatable {
  public let id: UInt64
  public let owner: UInt64
  public let device: UInt64
  public let kind: WakeSourceKind
  public let pattern: WakePattern?
  public internal(set) var enabled: Bool

  public init(
    id: UInt64, owner: UInt64, device: UInt64, kind: WakeSourceKind,
    pattern: WakePattern?, enabled: Bool
  ) {
    self.id = id
    self.owner = owner
    self.device = device
    self.kind = kind
    self.pattern = pattern
    self.enabled = enabled
  }
}

public struct WakeEvent: Equatable {
  public let source: UInt64
  public let owner: UInt64
  public let device: UInt64
  public let cause: WakeCause

  public init(source: UInt64, owner: UInt64, device: UInt64, cause: WakeCause) {
    self.source = source
    self.owner = owner
    self.device = device
    self.cause = cause
  }
}

/// Serialized wake-source registry. Registration authority has already been
/// checked by the power service; `owner` is the resolved process and `device`
/// the registered device, never caller-supplied attribution text. Activation
/// refuses disabled or unregistered sources and validates a network pattern
/// against the exact packet bytes before producing an attributed event.
public struct WakeSourceRegistry: Equatable {
  public let limit: Int
  private var sequence: UInt64 = 0
  private var count: Int = 0
  private var entries: [WakeSource] = []

  public init(limit: Int) {
    self.limit = max(0, limit)
  }

  public mutating func register(
    owner: UInt64, device: UInt64, kind: WakeSourceKind, pattern: WakePattern?
  ) -> UInt64 {
    guard owner != 0, device != 0, count < limit, sequence != UInt64.max else { return 0 }
    if kind == .networkPattern {
      guard let pattern, !pattern.data.isEmpty, pattern.data.count == pattern.mask.count
      else { return 0 }
    } else if pattern != nil {
      return 0
    }
    sequence += 1
    let source = WakeSource(
      id: sequence, owner: owner, device: device, kind: kind, pattern: pattern, enabled: true)
    if count == entries.count { entries.append(source) } else { entries[count] = source }
    count += 1
    return sequence
  }

  public mutating func unregister(owner: UInt64, id: UInt64) -> Bool {
    for i in 0..<count where entries[i].owner == owner && entries[i].id == id {
      count -= 1
      entries[i] = entries[count]
      return true
    }
    return false
  }

  public mutating func setEnabled(owner: UInt64, id: UInt64, enabled: Bool) -> Bool {
    for i in 0..<count where entries[i].owner == owner && entries[i].id == id {
      entries[i].enabled = enabled
      return true
    }
    return false
  }

  public mutating func dropProcess(_ owner: UInt64) {
    var kept = 0
    for i in 0..<count where entries[i].owner != owner {
      entries[kept] = entries[i]
      kept += 1
    }
    count = kept
  }

  public func activate(id: UInt64, packet: [UInt8]? = nil) -> WakeEvent? {
    for i in 0..<count where entries[i].id == id && entries[i].enabled {
      let source = entries[i]
      switch source.kind {
      case .interrupt:
        guard packet == nil else { return nil }
        return WakeEvent(source: id, owner: source.owner, device: source.device, cause: .interrupt)
      case .timer:
        guard packet == nil else { return nil }
        return WakeEvent(source: id, owner: source.owner, device: source.device, cause: .timer)
      case .policyChange:
        guard packet == nil else { return nil }
        return WakeEvent(source: id, owner: source.owner, device: source.device, cause: .policyChange)
      case .networkPattern:
        guard let packet, let pattern = source.pattern, pattern.matches(packet) else { return nil }
        return WakeEvent(
          source: id, owner: source.owner, device: source.device, cause: .networkPattern)
      }
    }
    return nil
  }
}
