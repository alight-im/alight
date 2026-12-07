import Foundation

/// Which repository the app opens on: the one the person uses, never the
/// first one in the list.
public enum RepositoryChoice: Sendable, Hashable {
  /// Open this repository.
  case repository(String)
  /// Ask: the person has several repositories and none stands out.
  case ask
  /// The account can read no repository.
  case none

  /// The choice among `repositories`:
  /// 1. `lastOpened` on this device, when the server still lists it;
  /// 2. else the one the person touched last (``RepositorySummary/touchedAt``);
  /// 3. else the only one;
  /// 4. else ``ask``.
  public static func pick(from repositories: [RepositorySummary], lastOpened: String?) -> RepositoryChoice {
    if let lastOpened, repositories.contains(where: { $0.name == lastOpened }) {
      return .repository(lastOpened)
    }
    let touched = repositories.compactMap { repository in repository.touchedAt.map { (repository.name, $0) } }
    if let latest = touched.max(by: { $0.1 < $1.1 }) { return .repository(latest.0) }
    switch repositories.count {
    case 0: return .none
    case 1: return .repository(repositories[0].name)
    default: return .ask
    }
  }

  /// The repositories in the order a switcher lists them: the ones the
  /// person touched, latest first, then the rest by name.
  public static func ordered(_ repositories: [RepositorySummary]) -> [RepositorySummary] {
    repositories.sorted { left, right in
      switch (left.touchedAt, right.touchedAt) {
      case (let l?, let r?): l > r
      case (.some, nil): true
      case (nil, .some): false
      case (nil, nil): left.name.localizedStandardCompare(right.name) == .orderedAscending
      }
    }
  }
}
