import CairnAPIExternalFramework

/// A lookup of indexed repository statistics or a changeset's signed delta.
public struct RepositoryStatistics: Sendable {
  /// Repository identifier.
  public let repository: String
  /// Repository-relative file or directory; empty selects the root.
  public let path: String
  /// Historical landed sequence, when selecting a snapshot.
  public let sequence: UInt64?
  /// Changeset request identifier, when selecting a delta.
  public let request: UInt64?
  /// Request revision, when explicitly selected.
  public let revision: UInt64?
  /// Optional stable language identifier used for presentation.
  public let language: String?
  /// Whether blank lines contribute to displayed totals.
  public let includeBlank: Bool
  /// Whether comment lines contribute to displayed totals.
  public let includeComments: Bool

  /// Validates command options before making a request.
  public init(arguments: Cli.Args) throws {
    guard let repository = arguments.get(0), !repository.isEmpty else {
      throw UsageError("missing repository")
    }
    func number(_ flag: String, positive: Bool) throws -> UInt64? {
      guard let text = arguments.value(flag) else { return nil }
      guard let value = UInt64(text), !positive || value > 0 else {
        throw UsageError("--\(flag) must be \(positive ? "a positive" : "a nonnegative") integer")
      }
      return value
    }
    let sequence = try number("at", positive: false)
    let request = try number("request", positive: true)
    let revision = try number("revision", positive: true)
    guard request == nil || sequence == nil else {
      throw UsageError("--at cannot be combined with --request")
    }
    guard revision == nil || request != nil else {
      throw UsageError("--revision requires --request")
    }
    let language = arguments.value("lang")
    guard language?.isEmpty != true else { throw UsageError("--lang must not be empty") }
    self.repository = repository
    self.path = arguments.get(1) ?? ""
    self.sequence = sequence
    self.request = request
    self.revision = revision
    self.language = language?.lowercased()
    self.includeBlank = !arguments.has("no-blank")
    self.includeComments = !arguments.has("no-comments")
  }

  /// Reads only the server's stored aggregate, without traversing files.
  public func execute(using api: ClientApi) async throws -> JSONValue {
    let base = "/repos/\(percentEncode(repository))"
    let endpoint: String
    if let request {
      endpoint = "\(base)/changesets/\(request)/stats?path=\(percentEncode(path))"
        + (revision.map { "&revision=\($0)" } ?? "")
    } else {
      endpoint = "\(base)/stats?path=\(percentEncode(path))"
        + (sequence.map { "&at=\($0)" } ?? "")
    }
    let response = try await api.get(endpoint)
    guard let status = response["status"]?.string, status == "ready" || status == "indexing" else {
      throw ClientError("statistics response has an invalid status")
    }
    if status == "ready" {
      guard response["sequence"]?.unsignedInteger != nil,
        response["path"]?.string != nil,
        response["rulesVersion"]?.unsignedInteger != nil,
        response["languages"]?.array != nil, response["excluded"]?.array != nil
      else {
        throw ClientError("statistics response has incomplete snapshot metadata or rows")
      }
    }
    return response
  }

  /// Applies presentation filters to ready rows and adds each selected line total.
  public func project(_ response: JSONValue) throws -> JSONValue {
    guard case .object(var fields) = response else {
      throw ClientError("statistics response is not an object")
    }
    guard response["status"]?.string == "ready" else { return response }
    for key in ["languages", "excluded"] {
      guard let rows = response[key]?.array else { throw ClientError("statistics response has no \(key) rows") }
      var selected: [JSONValue] = []
      for row in rows {
        guard case .object(var values) = row, let rowLanguage = row["language"]?.string else {
          throw ClientError("statistics row has no language")
        }
        if let language, rowLanguage.lowercased() != language { continue }
        func count(_ field: String) throws -> Int64 {
          guard let value = row[field]?.double, value.isFinite, value.rounded() == value,
                value >= Double(Int64.min), value < Double(Int64.max) else {
            throw ClientError("statistics row has an invalid \(field) count")
          }
          return Int64(value)
        }
        _ = try count("files")
        _ = try count("bytes")
        var total = try count("code")
        let comments = try count("comments")
        let blank = try count("blank")
        for value in [includeComments ? comments : nil, includeBlank ? blank : nil].compactMap({ $0 }) {
          let addition = total.addingReportingOverflow(value)
          guard !addition.overflow else { throw ClientError("statistics line total overflow") }
          total = addition.partialValue
        }
        values["lines"] = .number(Double(total))
        selected.append(.object(values))
      }
      fields[key] = .array(selected)
    }
    return .object(fields)
  }
}
