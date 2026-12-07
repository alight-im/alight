#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI

  /// The screen a ``CairnRoute`` opens, with its model made once for as long
  /// as the screen lives.
  public struct CairnRouteScreen: View {
    let route: CairnRoute
    let remote: any CairnRemote
    let repository: String

    public init(route: CairnRoute, remote: any CairnRemote, repository: String) {
      self.route = route
      self.remote = remote
      self.repository = repository
    }

    public var body: some View {
      switch route {
      case .folder(let path, let sequence):
        FolderRoute(remote: remote, repository: repository, path: path, sequence: sequence)
      case .file(let path, let sequence):
        FileRoute(remote: remote, repository: repository, path: path, sequence: sequence)
      case .changeset(let id):
        ChangesetRoute(remote: remote, repository: repository, id: id)
      case .landedChange(let sequence):
        LandedChangeRoute(remote: remote, repository: repository, sequence: sequence)
      case .allRequests:
        AllRequestsRoute(remote: remote, repository: repository)
      }
    }
  }

  struct FolderRoute: View {
    @State private var model: FolderModel

    init(remote: any CairnRemote, repository: String, path: String, sequence: UInt64?) {
      _model = State(initialValue: FolderModel(remote: remote, repository: repository, path: path, at: sequence))
    }

    var body: some View { FolderScreen(model: model) }
  }

  struct FileRoute: View {
    @State private var model: FileModel

    init(remote: any CairnRemote, repository: String, path: String, sequence: UInt64?) {
      _model = State(initialValue: FileModel(remote: remote, repository: repository, path: path, at: sequence))
    }

    var body: some View { FileScreen(model: model) }
  }

  /// A request's screen, its model made once for the id it shows.
  public struct ChangesetRoute: View {
    @State private var model: ChangesetModel

    public init(remote: any CairnRemote, repository: String, id: UInt64) {
      _model = State(initialValue: ChangesetModel(remote: remote, repository: repository, id: id))
    }

    public var body: some View { ChangesetScreen(model: model) }
  }

  /// Every request of the repository under one filter, opened from the
  /// inbox.
  struct AllRequestsRoute: View {
    @State private var model: ChangesetListModel

    init(remote: any CairnRemote, repository: String) {
      _model = State(initialValue: ChangesetListModel(remote: remote, repository: repository))
    }

    var body: some View {
      ChangesetListScreen(model: model)
        .navigationTitle("All Requests")
    }
  }

  /// A landed change's screen, its model made once for the sequence it shows.
  public struct LandedChangeRoute: View {
    @State private var model: LandedChangeModel

    public init(remote: any CairnRemote, repository: String, sequence: UInt64) {
      _model = State(initialValue: LandedChangeModel(remote: remote, repository: repository, sequence: sequence))
    }

    public var body: some View { LandedChangeScreen(model: model) }
  }

  extension View {
    /// Pushes the screen of each ``CairnRoute`` pushed on this stack.
    public func cairnRoutes(remote: any CairnRemote, repository: String) -> some View {
      navigationDestination(for: CairnRoute.self) { route in
        CairnRouteScreen(route: route, remote: remote, repository: repository)
      }
    }
  }
#endif
