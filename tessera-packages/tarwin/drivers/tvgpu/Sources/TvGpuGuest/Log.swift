/// KMetal log levels are exact members of a subsystem/category/level triple;
/// they are not a verbosity ordering. A rule for one level never enables or
/// disables another level.
public enum TvGpuLogLevel: UInt8, Sendable {
  case trace = 0
  case debug = 1
  case info = 2
  case notice = 3
  case warning = 4
  case error = 5
  case fault = 6
}

/// Deterministic one-in-sixty-four sampling, matching Tarwin's canonical log
/// policy: the first occurrence of a sampled triple is admitted and the next
/// sixty-three are filtered. The rate is not control input.
public enum TvGpuLogSampling {
  public static let interval: UInt64 = 64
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

/// One exact ordered rule. Sampling has no per-rule rate field: the action
/// names the spec's sample decision and `TvGpuLogSampling` supplies the one
/// deterministic rate.
public struct TvGpuLogListEntry: Equatable, Sendable {
  public let triple: TvGpuLogTriple
  public let action: TvGpuLogAction

  public init(triple: TvGpuLogTriple, action: TvGpuLogAction) {
    self.triple = triple
    self.action = action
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
  internal var sampleCursor: UInt64 = 0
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
      guard points[index].triple == nil, points[index].sampleCursor == 0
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

  private func resolution(for triple: TvGpuLogTriple) -> UInt8 {
    for slotIndex in entries.indices {
      guard let entry = entries[slotIndex].entry, entry.triple == triple else { continue }
      switch entry.action {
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
  /// Registration performs the ordered resolution once; later hot-path checks
  /// use the cached decision byte.
  public mutating func registerPoint(_ index: Int, triple: TvGpuLogTriple) -> Bool {
    guard Self.valid(index, count: points.count), points[index].triple == nil
    else { return false }
    points[index].triple = triple
    decisions[index] = resolution(for: triple)
    points[index].sampleCursor = 0
    return true
  }

  /// Remove one compile-time point at driver teardown. Removal fails closed;
  /// it does not make another point or process's category visible.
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
      points[index].sampleCursor + 1 == TvGpuLogSampling.interval
      ? 0 : points[index].sampleCursor + 1
    return false
  }
}
