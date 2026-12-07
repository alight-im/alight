import Foundation
import Observation

/// A list the server pages through, loaded a page at a time as the person
/// scrolls: the first page on ``reload()``, each next one on ``loadMore()``.
/// Nothing loads past what was asked for, so a list of a million requests
/// costs what the screen shows.
///
/// Items are kept once by identity: a page that repeats an item (the list
/// moved between pages) does not show it twice.
@MainActor @Observable
public final class PagedList<Item: Sendable & Hashable & Identifiable, Cursor: Sendable & Hashable>
where Item.ID: Sendable {
  /// Reads one page, starting at the cursor (the first page when nil).
  public typealias Fetch = @MainActor @Sendable (Cursor?) async throws -> Page<Item, Cursor>

  public private(set) var items: [Item] = []
  /// A page is being read.
  public private(set) var isLoading = false
  /// The first page has been read at least once.
  public private(set) var hasLoaded = false
  /// The last load's failure, if it failed.
  public private(set) var problem: CairnProblem?

  private var next: Cursor?
  private var reachedEnd = false
  private var seen: Set<Item.ID> = []
  /// Bumped by every reload, so a page that arrives after a newer reload
  /// started is dropped instead of mixed in.
  private var generation = 0
  private let operation: String
  private let fetch: Fetch

  /// A list whose pages `fetch` reads; `operation` names it in problems
  /// ("load the requests").
  public init(operation: String, fetch: @escaping Fetch) {
    self.operation = operation
    self.fetch = fetch
  }

  /// More pages remain after the loaded ones.
  public var hasMore: Bool { hasLoaded && !reachedEnd }

  /// Reads the first page again, replacing what was loaded.
  public func reload() async {
    generation += 1
    let current = generation
    isLoading = true
    defer { if current == generation { isLoading = false } }
    do {
      let page = try await fetch(nil)
      guard current == generation else { return }
      items = []
      seen = []
      append(page)
      hasLoaded = true
      problem = nil
    } catch {
      guard current == generation else { return }
      let problem = CairnProblem(operation, error)
      if !problem.isCancellation { self.problem = problem }
    }
  }

  /// Reads the next page, if there is one and none is being read.
  public func loadMore() async {
    guard hasMore, !isLoading else { return }
    let current = generation
    isLoading = true
    defer { if current == generation { isLoading = false } }
    do {
      let page = try await fetch(next)
      guard current == generation else { return }
      append(page)
      problem = nil
    } catch {
      guard current == generation else { return }
      let problem = CairnProblem(operation, error)
      if !problem.isCancellation { self.problem = problem }
    }
  }

  /// Loads the next page when `item` is among the last few shown: call it
  /// from each row's `onAppear`.
  public func loadMoreIfNeeded(after item: Item) async {
    guard hasMore, let index = items.lastIndex(where: { $0.id == item.id }), index >= items.count - 5 else { return }
    await loadMore()
  }

  private func append(_ page: Page<Item, Cursor>) {
    for item in page.items where seen.insert(item.id).inserted {
      items.append(item)
    }
    next = page.next
    reachedEnd = page.next == nil
  }
}
