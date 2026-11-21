/// Ember log levels are exact members of a subsystem/category/level triple;
/// they are not a verbosity ordering. A rule for one level never enables or
/// disables another level.
public enum TvGpuLogLevel: UInt8, Sendable {
  case fault = 1
  case error = 2
  case warning = 3
  case info = 4
  case debug = 5
  case trace = 6
}

/// The action of one ordered log-list rule. Sampling is an explicit control
/// decision, not implicit loss or a payload filter.
public enum TvGpuLogAction: UInt8, Sendable {
  case disable = 1
  case enable = 2
  case sample = 3
}

/// A driver-internal exact log identity. Numeric subsystem and category IDs
/// are assigned by the driver at compile time; they are never wire strings or
/// client-supplied payload bytes. Zero is invalid so an uninitialized triple
/// cannot become meaningful.
public struct TvGpuLogTriple: Equatable, Sendable {
  public let subsystem: UInt32
  public let category: UInt32
  public let level: TvGpuLogLevel

  public init?(subsystem: UInt32, category: UInt32, level: TvGpuLogLevel) {
    guard subsystem != 0, category != 0 else { return nil }
    self.subsystem = subsystem
    self.category = category
    self.level = level
  }
}

/// One exact ordered rule. `sampleInterval` is meaningful only for `.sample`:
/// N admits every Nth evaluation of a matching point. Canonical enable and
/// disable rules carry zero so two spellings of the same decision cannot
/// diverge.
public struct TvGpuLogListEntry: Equatable, Sendable {
  public let triple: TvGpuLogTriple
  public let action: TvGpuLogAction
  public let sampleInterval: UInt64

  public init?(
    triple: TvGpuLogTriple, action: TvGpuLogAction, sampleInterval: UInt64 = 0
  ) {
    switch action {
    case .disable, .enable:
      guard sampleInterval == 0 else { return nil }
    case .sample:
      guard sampleInterval > 1 else { return nil }
    }
    self.triple = triple
    self.action = action
    self.sampleInterval = sampleInterval
  }
}

/// Caller-owned ordered rule storage. A hole preserves the positions of the
/// other rules; removing a rule never silently reorders the list.
public struct TvGpuLogEntrySlot {
  internal var entry: TvGpuLogListEntry?
  public init() {}
}

/// Caller-owned compile-time log-point storage. The control object owns only
/// the cached decision and deterministic sampling cursor. It never stores a
/// message, command bytes, pixels, backing memory or a process-private payload.
public struct TvGpuLogPointSlot {
  internal var triple: TvGpuLogTriple?
  internal var sampleInterval: UInt64 = 0
  internal var sampleRemaining: UInt64 = 0
  public init() {}
}

/// Ordered log-list control for fixed compile-time driver log points. Rule
/// replacement recomputes each registered point's cached byte. The hot-path
/// query reads that byte and compares it with the disabled value before any
/// caller formats or emits a record; no allocation, IPC or lock is performed
/// here. SMP publication/atomicity of the byte is a platform composition
/// obligation of the driver service, as is passing only privacy-preserving
/// records after a point has been admitted.
///
/// The first live matching rule wins. A point with no exact match is
/// disabled. The parallel `decisions` bytes and point slots are direct-indexed
/// caller memory, so query cost does not scan the ordered list or grow with
/// rule count, log history or other adapters.
public struct TvGpuLogControl: ~Copyable {
  private static let disabledByte: UInt8 = 1
  private static let enabledByte: UInt8 = 2
  private static let sampledByte: UInt8 = 3

  private let entries: UnsafeMutableBufferPointer<TvGpuLogEntrySlot>
  private let points: UnsafeMutableBufferPointer<TvGpuLogPointSlot>
  private let decisions: UnsafeMutableBufferPointer<UInt8>

  public init?(
    entries: UnsafeMutableBufferPointer<TvGpuLogEntrySlot>,
    points: UnsafeMutableBufferPointer<TvGpuLogPointSlot>,
    decisions: UnsafeMutableBufferPointer<UInt8>
  ) {
    guard !entries.isEmpty, !points.isEmpty, points.count == decisions.count
    else { return nil }
    for index in entries.indices {
      guard entries[index].entry == nil else { return nil }
    }
    for index in points.indices {
      guard points[index].triple == nil,
        points[index].sampleInterval == 0,
        points[index].sampleRemaining == 0
      else { return nil }
      decisions[index] = Self.disabledByte
    }
    self.entries = entries
    self.points = points
    self.decisions = decisions
  }

  private static func valid(_ index: Int, count: Int) -> Bool {
    index >= 0 && index < count
  }

  private func resolution(for triple: TvGpuLogTriple) -> (byte: UInt8, interval: UInt64) {
    for slotIndex in entries.indices {
      guard let entry = entries[slotIndex].entry, entry.triple == triple else { continue }
      switch entry.action {
      case .disable: return (Self.disabledByte, 0)
      case .enable: return (Self.enabledByte, 0)
      case .sample: return (Self.sampledByte, entry.sampleInterval)
      }
    }
    return (Self.disabledByte, 0)
  }

  private mutating func recompute() {
    for index in points.indices {
      guard let triple = points[index].triple else {
        decisions[index] = Self.disabledByte
        points[index].sampleInterval = 0
        points[index].sampleRemaining = 0
        continue
      }
      let resolved = resolution(for: triple)
      decisions[index] = resolved.byte
      points[index].sampleInterval = resolved.interval
      points[index].sampleRemaining = resolved.interval
    }
  }

  /// Register one compile-time point in an exact empty direct-index slot.
  /// Registration performs the ordered resolution once; later hot-path checks
  /// use the cached decision byte.
  public mutating func registerPoint(_ index: Int, triple: TvGpuLogTriple) -> Bool {
    guard Self.valid(index, count: points.count), points[index].triple == nil
    else { return false }
    points[index].triple = triple
    let resolved = resolution(for: triple)
    decisions[index] = resolved.byte
    points[index].sampleInterval = resolved.interval
    points[index].sampleRemaining = resolved.interval
    return true
  }

  /// Remove one compile-time point at driver teardown. Removal fails closed;
  /// it does not make another point or process's category visible.
  public mutating func unregisterPoint(_ index: Int) -> Bool {
    guard Self.valid(index, count: points.count), points[index].triple != nil
    else { return false }
    points[index].triple = nil
    points[index].sampleInterval = 0
    points[index].sampleRemaining = 0
    decisions[index] = Self.disabledByte
    return true
  }

  /// Replace or remove one exact ordered rule, then refresh the fixed cache.
  /// Rule slots never compact: the ordinal position of every other rule is
  /// preserved. This is control-plane work and is caller-serialized with
  /// platform publication of the cached bytes.
  public mutating func setEntry(_ index: Int, entry: TvGpuLogListEntry?) -> Bool {
    guard Self.valid(index, count: entries.count) else { return false }
    entries[index].entry = entry
    recompute()
    return true
  }

  /// The disabled fast path. Its defining comparison is the cached byte
  /// against the disabled value; callers must make this check before building
  /// any log message or touching payload memory. An invalid point fails closed.
  public func isDisabled(_ index: Int) -> Bool {
    guard Self.valid(index, count: decisions.count) else { return true }
    return decisions[index] == Self.disabledByte
  }

  /// Evaluate one admitted event. Enabled points admit every event; sampled
  /// points admit every Nth event deterministically and reset that sequence
  /// when control state changes. The method stores no event and therefore has
  /// no history-dependent cost.
  public mutating func shouldLog(_ index: Int) -> Bool {
    if isDisabled(index) { return false }
    guard Self.valid(index, count: points.count), points[index].triple != nil
    else { return false }
    if decisions[index] == Self.enabledByte { return true }
    guard decisions[index] == Self.sampledByte, points[index].sampleInterval > 1
    else { return false }
    if points[index].sampleRemaining > 1 {
      points[index].sampleRemaining -= 1
      return false
    }
    points[index].sampleRemaining = points[index].sampleInterval
    return true
  }
}
