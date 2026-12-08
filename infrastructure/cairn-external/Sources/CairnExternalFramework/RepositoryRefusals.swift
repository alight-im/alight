import CairnAPIExternalFramework

/// A request to inspect or atomically change a repository's refusal patterns.
public enum RepositoryRefusals: Sendable, Equatable {
  /// Reads the repository's configured patterns.
  case list(repository: String)
  /// Adds one pattern without replacing other rules.
  case add(repository: String, pattern: String)
  /// Removes one pattern without replacing other rules.
  case remove(repository: String, pattern: String)

  /// Validates the command's positional arguments before contacting a server.
  public init(arguments: Cli.Args) throws {
    let values = arguments.positionalArguments()
    guard let repository = values.first, !repository.isEmpty else {
      throw UsageError("missing repository")
    }
    switch values.count {
    case 1:
      self = .list(repository: repository)
    case 3:
      guard !values[2].isEmpty else { throw UsageError("pattern must not be empty") }
      switch values[1] {
      case "add": self = .add(repository: repository, pattern: values[2])
      case "remove": self = .remove(repository: repository, pattern: values[2])
      default: throw UsageError("unknown refusals subcommand `\(values[1])`: add or remove")
      }
    default:
      throw UsageError("usage: cairn refusals <repo> [add <pattern> | remove <pattern>]")
    }
  }

  /// Sends the request and verifies the returned pattern list.
  public func execute(using api: ClientApi) async throws -> JSONValue {
    let response: JSONValue
    switch self {
    case .list(let repository):
      response = try await api.get("/repos/\(percentEncode(repository))/refusals")
    case .add(let repository, let pattern):
      response = try await api.post(
        "/repos/\(percentEncode(repository))/refusals/add", body: .object(["pattern": .string(pattern)]))
    case .remove(let repository, let pattern):
      response = try await api.post(
        "/repos/\(percentEncode(repository))/refusals/remove", body: .object(["pattern": .string(pattern)]))
    }
    guard let items = response["items"]?.array, items.allSatisfy({ $0.string != nil }) else {
      throw ClientError("repository refusal response has no pattern list")
    }
    return response
  }
}
