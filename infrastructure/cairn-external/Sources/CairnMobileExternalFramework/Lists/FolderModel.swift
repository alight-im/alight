import Foundation
import Observation

/// One folder of a repository, paged from the server.
///
/// Browsing at main pins the folder to the sequence its first page was read
/// at, so later pages come from the same snapshot even when main moves
/// between them.
@MainActor @Observable
public final class FolderModel {
  public let repository: String
  /// The folder's path; empty for the root.
  public let path: String
  /// The sequence asked for; nil for main.
  public let requestedSequence: UInt64?
  public let entries: PagedList<FolderEntry, String>
  private let pin: SequencePin

  /// How many members one page holds.
  public static let pageSize = 200

  public init(remote: any CairnRemote, repository: String, path: String, at sequence: UInt64?) {
    self.repository = repository
    self.path = path
    requestedSequence = sequence
    let pin = SequencePin(sequence)
    self.pin = pin
    entries = PagedList(operation: "load \(path.isEmpty ? repository : path)") { after in
      let page = try await remote.folder(
        path, in: repository, at: after == nil ? sequence : pin.sequence, after: after, limit: Self.pageSize)
      pin.sequence = page.sequence
      return Page(items: page.entries, next: page.next)
    }
  }

  /// The sequence the folder is shown at, once its first page was read.
  public var sequence: UInt64? { pin.sequence }
}

/// The sequence a paged snapshot read is pinned to, shared by the model and
/// its page reader.
@MainActor @Observable
final class SequencePin {
  var sequence: UInt64?

  init(_ sequence: UInt64?) {
    self.sequence = sequence
  }
}

/// One file of a repository, its lines paged from the server.
@MainActor @Observable
public final class FileModel {
  public let repository: String
  public let path: String
  /// The sequence asked for; nil for main.
  public let requestedSequence: UInt64?

  /// The lines read so far, from the first.
  public private(set) var lines: [String] = []
  /// How many lines the file has, once the first page was read.
  public private(set) var totalLines: Int?
  /// The file is binary or too large to show as text.
  public private(set) var isBinary = false
  /// The file's size in bytes, once read.
  public private(set) var size: UInt64?
  /// The sequence the file is shown at, once read.
  public private(set) var sequence: UInt64?
  public private(set) var isLoading = false
  public private(set) var problem: CairnProblem?

  private let remote: any CairnRemote

  /// How many lines one page holds.
  public static let pageSize = 500

  public init(remote: any CairnRemote, repository: String, path: String, at sequence: UInt64?) {
    self.remote = remote
    self.repository = repository
    self.path = path
    requestedSequence = sequence
  }

  /// More lines remain after the loaded ones.
  public var hasMore: Bool {
    guard let totalLines else { return false }
    return lines.count < totalLines
  }

  /// Reads the first page again.
  public func reload() async {
    lines = []
    totalLines = nil
    sequence = nil
    await loadMore()
  }

  /// Reads the next page of lines.
  public func loadMore() async {
    guard !isLoading, totalLines == nil || hasMore else { return }
    isLoading = true
    defer { isLoading = false }
    do {
      let page = try await remote.lines(
        of: path, in: repository, at: sequence ?? requestedSequence, from: lines.count, limit: Self.pageSize)
      sequence = page.sequence
      size = page.size
      switch page.content {
      case .text(let first, let newLines, let total):
        guard first == lines.count else { return }
        lines += newLines
        totalLines = total
        isBinary = false
      case .binary:
        isBinary = true
        totalLines = 0
      }
      problem = nil
    } catch {
      let problem = CairnProblem("read \(path)", error)
      if !problem.isCancellation { self.problem = problem }
    }
  }
}
