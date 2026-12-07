import Foundation

/// The app's sections: tabs on iPhone, sidebar rows on iPad.
public enum CairnSection: String, CaseIterable, Identifiable, Hashable, Sendable {
  case requests
  case files
  case history
  case health

  public var id: Self { self }

  public var title: String {
    switch self {
    case .requests: "Requests"
    case .files: "Files"
    case .history: "History"
    case .health: "Server"
    }
  }

  /// The SF Symbol that stands for the section.
  public var systemImage: String {
    switch self {
    case .requests: "arrow.triangle.pull"
    case .files: "folder"
    case .history: "clock.arrow.circlepath"
    case .health: "waveform.path.ecg"
    }
  }

  /// Whether the section lists things beside a detail column on iPad.
  public var hasDetailColumn: Bool {
    switch self {
    case .requests, .history: true
    case .files, .health: false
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
}
