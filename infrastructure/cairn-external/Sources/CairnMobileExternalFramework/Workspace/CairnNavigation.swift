import Foundation

/// The app's places: icon-only tabs on iPhone, sidebar rows on iPad. Server
/// health is not a place: it shows only while something is wrong, and in
/// Settings.
public enum CairnSection: String, CaseIterable, Identifiable, Hashable, Sendable {
  /// What needs the person: requests to review, their own, what landed.
  case inbox
  /// The repository's files.
  case code
  /// Landed changes.
  case history

  public var id: Self { self }

  public var title: String {
    switch self {
    case .inbox: "Inbox"
    case .code: "Code"
    case .history: "History"
    }
  }

  /// The SF Symbol that stands for the section; each reads without a label
  /// (a tray of things waiting, a page of code, a clock).
  public var systemImage: String {
    switch self {
    case .inbox: "tray.full"
    case .code: "chevron.left.forwardslash.chevron.right"
    case .history: "clock"
    }
  }

  /// Whether the section lists things beside a detail column on iPad.
  public var hasDetailColumn: Bool {
    switch self {
    case .inbox, .history: true
    case .code: false
    }
  }
}

/// A screen a row can open, pushed on a navigation stack.
public enum CairnRoute: Hashable, Sendable {
  /// A folder at a sequence (main when nil).
  case folder(path: String, at: UInt64?)
  /// A file at a sequence (main when nil).
  case file(path: String, at: UInt64?)
  case changeset(UInt64)
  /// The change that landed as this sequence.
  case landedChange(UInt64)
  /// Every request of the repository, under a filter.
  case allRequests
}
