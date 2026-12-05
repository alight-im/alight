/// KMetal log levels are exact members of a subsystem/category/level triple;
/// they are not a verbosity ordering. A rule for one level never enables or
/// disables another level (Tarwin.md section 22.10 rule 4).
public enum KMetalLogLevel: UInt8, Sendable {
  case trace = 0
  case debug = 1
  case info = 2
  case notice = 3
  case warning = 4
  case error = 5
  case fault = 6
}

/// Deterministic one-in-sixty-four sampling, Tarwin's canonical log policy:
/// the first occurrence of a sampled triple is admitted and the next
/// sixty-three are filtered. The rate is not control input.
public enum KMetalLogSampling {
  public static let interval: UInt64 = 64
}

/// The action of one ordered log rule. Sampling is an explicit control
/// decision, not implicit loss or a payload filter.
public enum KMetalLogAction: UInt8, Sendable {
  case disable = 0
  case enable = 1
  case sample = 2
}

/// A driver-internal exact log identity. Numeric subsystem and category IDs
/// are assigned by the driver at compile time; they are never wire strings or
/// client-supplied payload bytes. Zero is invalid so uninitialized storage
/// cannot become a meaningful point.
public struct KMetalLogTriple: Equatable, Sendable {
  public let subsystem: UInt32
  public let category: UInt32
  public let level: KMetalLogLevel

  public init?(subsystem: UInt32, category: UInt32, level: KMetalLogLevel) {
    guard subsystem != 0, category != 0 else { return nil }
    self.subsystem = subsystem
    self.category = category
    self.level = level
  }
}

/// One exact ordered rule. The first live rule matching a point's whole
/// triple wins; a point with no match is disabled.
public struct KMetalLogRule: Equatable, Sendable {
  public let triple: KMetalLogTriple
  public let action: KMetalLogAction

  public init(triple: KMetalLogTriple, action: KMetalLogAction) {
    self.triple = triple
    self.action = action
  }
}

/// Caller-owned ordered rule storage. A hole preserves the ordinal positions
/// of the other rules; removing a rule never silently reorders the list.
public struct KMetalLogRuleSlot {
  internal var rule: KMetalLogRule?
  public init() {}
}

/// Caller-owned compile-time log-point storage. The control object owns only
/// the cached decision and deterministic sampling cursor. It never stores a
/// message, command bytes, pixels, backing memory or a process-private payload.
public struct KMetalLogPointSlot {
  internal var triple: KMetalLogTriple?
  internal var sampleCursor: UInt64 = 0
  public init() {}
}

/// Ordered subsystem/category/level log control for fixed compile-time
/// driver log points (Tarwin.md section 22.10 rule 4).
///
/// Rule changes are control-plane work: each change recomputes the cached
/// decision byte of every registered point. The logging fast path reads that
/// one byte and compares it with the disabled value before the caller formats
/// a record, evaluates message arguments, allocates, sends IPC or takes a
/// lock. Since the cache is parallel direct-indexed caller memory, that check
/// never scans the ordered rule list or grows with rule count, log history or
/// other adapters. SMP publication and atomicity of the cached bytes are the
/// driver service's platform composition obligations, as is emitting only
/// privacy-preserving records after a point is admitted.
///
/// Rules match exact triples. Removal leaves a hole rather than compacting,
/// so ordinal positions cannot change accidentally. Unregistering a point
/// fails closed: its decision byte becomes disabled and no payload state is
/// retained.
public struct KMetalLogControl: ~Copyable {
  private static let disabledByte: UInt8 = 0
  private static let enabledByte: UInt8 = 1
  private static let sampledByte: UInt8 = 2

  private let rules: UnsafeMutableBufferPointer<KMetalLogRuleSlot>
  private let points: UnsafeMutableBufferPointer<KMetalLogPointSlot>
  private let decisions: UnsafeMutableBufferPointer<UInt8>

  /// Take caller-owned empty storage. `decisions` must be parallel to
  /// `points`; every point starts disabled.
  public init?(
    rules: UnsafeMutableBufferPointer<KMetalLogRuleSlot>,
    points: UnsafeMutableBufferPointer<KMetalLogPointSlot>,
    decisions: UnsafeMutableBufferPointer<UInt8>
  ) {
    guard !rules.isEmpty, !points.isEmpty, points.count == decisions.count
    else { return nil }
    for index in rules.indices where rules[index].rule != nil { return nil }
    for index in points.indices {
      guard points[index].triple == nil, points[index].sampleCursor == 0
      else { return nil }
      decisions[index] = Self.disabledByte
    }
    self.rules = rules
    self.points = points
    self.decisions = decisions
  }

  private static func valid(_ index: Int, count: Int) -> Bool {
    index >= 0 && index < count
  }

  private func resolution(for triple: KMetalLogTriple) -> UInt8 {
    for index in rules.indices {
      guard let rule = rules[index].rule, rule.triple == triple else { continue }
      switch rule.action {
      case .disable: return Self.disabledByte
      case .enable: return Self.enabledByte
      case .sample: return Self.sampledByte
      }
    }
    return Self.disabledByte
  }

  private mutating func recompute() {
    for index in points.indices {
      guard let triple = points[index].triple else {
        decisions[index] = Self.disabledByte
        points[index].sampleCursor = 0
        continue
      }
      decisions[index] = resolution(for: triple)
      points[index].sampleCursor = 0
    }
  }

  /// Register one compile-time point in an exact empty direct-index slot.
  /// Registration performs the ordered resolution once; later hot-path
  /// checks use the cached decision byte.
  public mutating func registerPoint(_ index: Int, triple: KMetalLogTriple) -> Bool {
    guard Self.valid(index, count: points.count), points[index].triple == nil
    else { return false }
    points[index].triple = triple
    decisions[index] = resolution(for: triple)
    points[index].sampleCursor = 0
    return true
  }

  /// Remove one compile-time point at driver teardown. Removal fails closed;
  /// it cannot make another point or process's category visible.
  public mutating func unregisterPoint(_ index: Int) -> Bool {
    guard Self.valid(index, count: points.count), points[index].triple != nil
    else { return false }
    points[index].triple = nil
    points[index].sampleCursor = 0
    decisions[index] = Self.disabledByte
    return true
  }

  /// Replace or remove one exact ordered rule, then refresh the fixed cache.
  /// Rule slots never compact: the ordinal position of every other rule is
  /// preserved. This is control-plane work and is caller-serialized with
  /// platform publication of the cached bytes.
  public mutating func setRule(_ index: Int, rule: KMetalLogRule?) -> Bool {
    guard Self.valid(index, count: rules.count) else { return false }
    rules[index].rule = rule
    recompute()
    return true
  }

  /// The disabled fast path. Its defining comparison is the cached byte
  /// against the disabled value; callers make this check before building any
  /// log message or touching payload memory. An invalid point fails closed.
  public func isDisabled(_ index: Int) -> Bool {
    guard Self.valid(index, count: decisions.count) else { return true }
    return decisions[index] == Self.disabledByte
  }

  /// Evaluate one admitted event. Enabled points admit every event. A sampled
  /// point admits the first event after control resolution, filters the next
  /// sixty-three, and resets that sequence when control state changes. The
  /// method stores no event and therefore has no history-dependent cost.
  public mutating func shouldLog(_ index: Int) -> Bool {
    if isDisabled(index) { return false }
    guard Self.valid(index, count: points.count), points[index].triple != nil
    else { return false }
    if decisions[index] == Self.enabledByte { return true }
    guard decisions[index] == Self.sampledByte else { return false }
    if points[index].sampleCursor == 0 {
      points[index].sampleCursor = 1
      return true
    }
    points[index].sampleCursor =
      points[index].sampleCursor + 1 == KMetalLogSampling.interval
      ? 0 : points[index].sampleCursor + 1
    return false
  }
}
