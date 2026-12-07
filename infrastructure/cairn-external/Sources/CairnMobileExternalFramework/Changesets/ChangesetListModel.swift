import Foundation
import Observation

/// A repository's changeset requests under one filter, paged from the
/// server. Changing the filter starts a new list.
@MainActor @Observable
public final class ChangesetListModel {
  public let repository: String
  public private(set) var filter: ChangesetFilter
  public private(set) var changesets: PagedList<ChangesetSummary, UInt64>
  private let remote: any CairnRemote

  /// How many requests one page holds.
  public static let pageSize = 50

  public init(remote: any CairnRemote, repository: String, filter: ChangesetFilter = .open) {
    self.remote = remote
    self.repository = repository
    self.filter = filter
    changesets = Self.list(remote: remote, repository: repository, filter: filter)
  }

  /// Shows `filter`'s requests from their first page.
  public func show(_ filter: ChangesetFilter) async {
    guard filter != self.filter || !changesets.hasLoaded else { return }
    self.filter = filter
    changesets = Self.list(remote: remote, repository: repository, filter: filter)
    await changesets.reload()
  }

  private static func list(
    remote: any CairnRemote, repository: String, filter: ChangesetFilter
  ) -> PagedList<ChangesetSummary, UInt64> {
    PagedList(operation: "load the requests") { cursor in
      try await remote.changesets(in: repository, filter: filter, cursor: cursor, limit: pageSize)
    }
  }
}
