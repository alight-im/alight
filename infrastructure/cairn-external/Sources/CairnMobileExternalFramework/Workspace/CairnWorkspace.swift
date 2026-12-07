import Foundation
import Observation

/// What the signed-in app shows across its sections: the repositories, the
/// one being browsed with its overview, and the server's health.
@MainActor @Observable
public final class CairnWorkspace {
  public let remote: any CairnRemote
  /// The server's address, as signed in.
  public let server: String

  public private(set) var repositories: [RepositorySummary] = []
  public private(set) var hasLoadedRepositories = false
  /// The repository the sections show.
  public private(set) var repository: String?
  public private(set) var overview: RepositoryOverview?
  public private(set) var health: ServerHealth?
  /// The last health check could not reach the server.
  public private(set) var healthProblem: CairnProblem?
  public private(set) var isRefreshing = false
  /// The last failure, for the app to show.
  public var problem: CairnProblem?

  /// A workspace over `connection`, browsing `repository` when it is one
  /// the server lists (the app keeps the last one browsed).
  public init(connection: CairnConnection, repository: String? = nil) {
    remote = connection.remote
    server = connection.credentials.server
    self.repository = repository
  }

  /// The repository the person chose themselves (``select(_:)``), for the
  /// app to keep for the next launch; nil until they choose.
  public private(set) var chosenRepository: String?

  /// Whether the person has to choose a repository: they have several and
  /// none was opened here or touched by them.
  public private(set) var needsRepositoryChoice = false

  /// Reads the repository list and the browsed repository's overview. With
  /// no repository chosen yet, or one the server no longer lists, it opens
  /// the one ``RepositoryChoice`` picks, or asks.
  public func refresh() async {
    isRefreshing = true
    defer { isRefreshing = false }
    do {
      repositories = try await remote.repositories()
      hasLoadedRepositories = true
      problem = nil
    } catch {
      record(CairnProblem("load the repositories", error))
      return
    }
    switch RepositoryChoice.pick(from: repositories, lastOpened: repository) {
    case .repository(let name):
      repository = name
      needsRepositoryChoice = false
    case .ask:
      repository = nil
      needsRepositoryChoice = true
    case .none:
      repository = nil
      needsRepositoryChoice = false
    }
    await refreshOverview()
  }

  /// Browses `name`.
  public func select(_ name: String) async {
    needsRepositoryChoice = false
    chosenRepository = name
    guard name != repository else { return }
    repository = name
    overview = nil
    await refreshOverview()
  }

  /// Reads the browsed repository's overview again.
  public func refreshOverview() async {
    guard let repository else {
      overview = nil
      return
    }
    do {
      let overview = try await remote.overview(of: repository)
      guard repository == self.repository else { return }
      self.overview = overview
    } catch {
      record(CairnProblem("load \(repository)", error))
    }
  }

  /// Asks the server how it is.
  public func checkHealth() async {
    do {
      health = try await remote.health()
      healthProblem = nil
    } catch {
      let problem = CairnProblem("reach \(server)", error)
      if !problem.isCancellation { healthProblem = problem }
    }
  }

  /// Checks the server's health now and every `interval` after, until the
  /// task running it is cancelled.
  public func watchHealth(every interval: Duration) async {
    while true {
      await checkHealth()
      do {
        try await Task.sleep(for: interval)
      } catch {
        // Cancellation: the screen showing health closed.
        record(CairnProblem("watch the server's health", error))
        return
      }
    }
  }

  private func record(_ problem: CairnProblem) {
    if !problem.isCancellation { self.problem = problem }
  }
}
