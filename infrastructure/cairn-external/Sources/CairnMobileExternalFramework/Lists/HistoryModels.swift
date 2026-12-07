import Foundation
import Observation

/// A repository's landed changes, newest first, paged from the server.
@MainActor @Observable
public final class HistoryModel {
  public let repository: String
  public let entries: PagedList<HistoryEntry, UInt64>

  /// How many entries one page holds.
  public static let pageSize = 50

  public init(remote: any CairnRemote, repository: String) {
    self.repository = repository
    entries = PagedList(operation: "load the history") { before in
      try await remote.history(of: repository, before: before, limit: Self.pageSize)
    }
  }
}

/// One landed change and the files it touched, paged from the server.
@MainActor @Observable
public final class LandedChangeModel {
  public let repository: String
  public let sequence: UInt64
  public let files: PagedList<ChangedFile, String>
  private let holder: EntryHolder

  /// How many files one page holds.
  public static let pageSize = 200

  public init(remote: any CairnRemote, repository: String, sequence: UInt64) {
    self.repository = repository
    self.sequence = sequence
    let holder = EntryHolder()
    self.holder = holder
    files = PagedList(operation: "load change \(sequence)") { after in
      let page = try await remote.landedChange(sequence, in: repository, after: after, limit: Self.pageSize)
      holder.entry = page.entry
      return Page(items: page.files, next: page.next)
    }
  }

  /// The history entry, once the first page was read.
  public var entry: HistoryEntry? { holder.entry }
}

/// The entry a landed change's first page carried, observed by the views.
@MainActor @Observable
final class EntryHolder {
  var entry: HistoryEntry?
}
