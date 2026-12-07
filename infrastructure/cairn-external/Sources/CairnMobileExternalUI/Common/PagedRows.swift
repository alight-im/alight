#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI

  /// The rows of a ``PagedList``: each item's row, the next page read as the
  /// last rows appear, then a spinner, a retry row or nothing at the end.
  public struct PagedRows<Item: Sendable & Hashable & Identifiable, Cursor: Sendable & Hashable, Row: View>: View
  where Item.ID: Sendable {
    let list: PagedList<Item, Cursor>
    @ViewBuilder let row: (Item) -> Row

    /// Rows of `list`, each drawn by `row`.
    public init(_ list: PagedList<Item, Cursor>, @ViewBuilder row: @escaping (Item) -> Row) {
      self.list = list
      self.row = row
    }

    public var body: some View {
      ForEach(list.items) { item in
        row(item)
          .task { await list.loadMoreIfNeeded(after: item) }
      }
      if list.isLoading {
        HStack {
          Spacer()
          ProgressView()
          Spacer()
        }
        .listRowSeparator(.hidden)
      } else if let problem = list.problem {
        ProblemRow(problem: problem) {
          if list.hasLoaded { await list.loadMore() } else { await list.reload() }
        }
      }
    }
  }

  /// Where the screens send the failures they show. Without one, a failure
  /// is written in the list where it happened; an app with its own way of
  /// showing errors (banners) installs one with
  /// `.environment(\.cairnProblemReporter, …)`, and the list keeps only its
  /// Try Again button.
  public struct CairnProblemReporter: Sendable {
    let report: @MainActor @Sendable (CairnProblem) -> Void

    /// A reporter that hands each new failure to `report`.
    public init(_ report: @escaping @MainActor @Sendable (CairnProblem) -> Void) {
      self.report = report
    }
  }

  extension EnvironmentValues {
    /// Where failures go; nil writes them inline.
    @Entry public var cairnProblemReporter: CairnProblemReporter?
  }

  /// A failure in a list, with a button that tries again.
  public struct ProblemRow: View {
    let problem: CairnProblem
    let retry: @MainActor () async -> Void
    @Environment(\.cairnProblemReporter) private var reporter

    public init(problem: CairnProblem, retry: @escaping @MainActor () async -> Void) {
      self.problem = problem
      self.retry = retry
    }

    public var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        if reporter == nil {
          Label(problem.summary, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        Button("Try Again", systemImage: "arrow.clockwise") { Task { await retry() } }
          .font(.callout.weight(.semibold))
      }
      .padding(.vertical, 4)
      .onChange(of: problem, initial: true) { _, problem in reporter?.report(problem) }
    }
  }

  /// The empty state of a list that loaded and holds nothing.
  struct EmptyListState: View {
    let title: String
    let systemImage: String
    let text: String

    var body: some View {
      ContentUnavailableView(title, systemImage: systemImage, description: Text(text))
    }
  }

  extension Date {
    /// "3 min ago", "2 days ago".
    var relative: String {
      formatted(.relative(presentation: .named))
    }
  }

  extension UInt64 {
    /// A byte count as "12 KB".
    var byteCount: String {
      Int64(clamping: self).formatted(.byteCount(style: .file))
    }
  }
#endif
