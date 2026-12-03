/// Machine-readable evidence of one bootless artifact consistency check, one
/// tab-separated row per checked boot: architecture, configuration, verdict
/// and the recorded boundary the verdict compares against (`-` when the
/// ledger has no entry or the verdict needs none). The host-suite runner
/// preserves this file out of the checker's scratch work directory, so a
/// passing or failing run leaves an auditable row per boot rather than only
/// a transcript of standard output.
public struct BoundaryValidationReport: Equatable, Sendable {
  public enum Verdict: String, Sendable {
    /// The artifact fact agrees with the recorded boundary.
    case agrees
    /// The ledger has no entry for the boot.
    case unrecorded
    /// The artifact fact regressed against the recorded boundary.
    case regressed
    /// The artifact fact advanced past what the ledger records; the boundary
    /// is stale until a QEMU boot establishes the new one.
    case stale
    /// The artifact fact and the recorded boundary carry inconsistent markers.
    case inconsistent
  }

  public struct Row: Equatable, Sendable {
    public var architecture: String
    public var configuration: String
    public var verdict: Verdict
    public var detail: String

    public init(architecture: String, configuration: String, verdict: Verdict, detail: String) {
      self.architecture = architecture
      self.configuration = configuration
      self.verdict = verdict
      self.detail = detail
    }
  }

  public private(set) var rows: [Row] = []

  public init() {}

  public mutating func record(
    architecture: String, configuration: String, verdict: Verdict, detail: String
  ) {
    rows.append(
      Row(architecture: architecture, configuration: configuration, verdict: verdict, detail: detail))
  }

  public static let header = "architecture\tconfiguration\tverdict\tdetail\n"

  /// The report's rows as text, in the order they were recorded.
  public var text: String {
    Self.header + rows.map { row in
      [row.architecture, row.configuration, row.verdict.rawValue, row.detail]
        .joined(separator: "\t") + "\n"
    }.joined()
  }
}
