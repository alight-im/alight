/// The three architectures section 2 names.
public enum Architecture: String, CaseIterable, Sendable {
  case aarch64, x64, rv64
}

/// The recorded boundary of each boot the harness runs: one line per boot,
/// tab separated: architecture, firmware configuration, last stage reached,
/// boundary stage, comma separated reasons. `-` stands for an absent stage.
/// Lines that start with `#` and empty lines are comments.
public struct BoundaryLedger: Equatable, Sendable {
  public struct Key: Hashable, Sendable {
    public var architecture: Architecture
    public var configuration: String

    public init(architecture: Architecture, configuration: String) {
      self.architecture = architecture
      self.configuration = configuration
    }
  }

  public private(set) var entries: [Key: ChainResult] = [:]
  private var order: [Key] = []

  public init() {}

  public enum Malformed: Error, Equatable {
    case line(Int)
    case duplicate(Int)
  }

  public init(text: String) throws {
    var number = 0
    for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
      number += 1
      let line = raw.last == "\r" ? raw.dropLast() : raw
      if line.isEmpty || line.first == "#" { continue }
      let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
      guard fields.count == 5, let architecture = Architecture(rawValue: String(fields[0])),
        !fields[1].isEmpty,
        let reached = Self.stage(fields[2]), let boundary = Self.stage(fields[3])
      else { throw Malformed.line(number) }
      var reasons: [BoundaryReason] = []
      if fields[4] != "-" {
        for name in fields[4].split(separator: ",", omittingEmptySubsequences: false) {
          guard let reason = BoundaryReason(rawValue: String(name)) else {
            throw Malformed.line(number)
          }
          reasons.append(reason)
        }
      }
      let key = Key(architecture: architecture, configuration: String(fields[1]))
      guard entries[key] == nil else { throw Malformed.duplicate(number) }
      record(ChainResult(reached: reached, boundary: boundary, reasons: reasons), for: key)
    }
  }

  private static func stage(_ field: Substring) -> BootStage?? {
    if field == "-" { return .some(nil) }
    guard let stage = BootStage(rawValue: String(field)) else { return nil }
    return .some(stage)
  }

  public mutating func record(_ result: ChainResult, for key: Key) {
    if entries.updateValue(result, forKey: key) == nil { order.append(key) }
  }

  /// One ledger line for a result, without a terminator.
  public static func line(_ result: ChainResult, for key: Key) -> String {
    let reasons = result.reasons.isEmpty
      ? "-" : result.reasons.map(\.rawValue).joined(separator: ",")
    return [
      key.architecture.rawValue, key.configuration, result.reached?.rawValue ?? "-",
      result.boundary?.rawValue ?? "-", reasons,
    ].joined(separator: "\t")
  }

  /// The ledger's entries as text, in the order they were recorded.
  public var text: String {
    order.map { Self.line(entries[$0]!, for: $0) + "\n" }.joined()
  }

  /// How an observed boot compares with what the ledger records for it.
  public enum Comparison: Equatable, Sendable {
    /// The boot stopped where the ledger says, for the same reasons.
    case agrees
    /// The boot got further than recorded: the ledger is out of date.
    case advanced(from: ChainResult)
    /// The boot stopped earlier than recorded.
    case regressed(from: ChainResult)
    /// Same boundary, different reasons.
    case reasonsChanged(from: ChainResult)
    /// The ledger has no entry for this boot.
    case unrecorded
  }

  /// The keys in `keys` the ledger has no entry for, in the order given.
  public func missing(_ keys: [Key]) -> [Key] {
    keys.filter { entries[$0] == nil }
  }

  public func compare(_ observed: ChainResult, for key: Key) -> Comparison {
    guard let recorded = entries[key] else { return .unrecorded }
    if recorded == observed { return .agrees }
    switch (recorded.boundary, observed.boundary) {
    case (nil, nil): return .reasonsChanged(from: recorded)
    case (nil, _?): return .regressed(from: recorded)
    case (_?, nil): return .advanced(from: recorded)
    case (let old?, let new?):
      if new > old { return .advanced(from: recorded) }
      if new < old { return .regressed(from: recorded) }
      return .reasonsChanged(from: recorded)
    }
  }
}
