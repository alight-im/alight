#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI

  /// The open-source Cairn app: sign in to a Cairn server with a token, then
  /// the repositories' requests, files, history and the server's health, in
  /// plain SwiftUI. A sidebar and columns at regular width (iPad), a tab bar
  /// at compact width (iPhone).
  public struct CairnMobileRootView: View {
    @State private var session: CairnSession

    /// The app over `session`.
    public init(session: CairnSession) {
      _session = State(initialValue: session)
    }

    public var body: some View {
      Group {
        switch session.phase {
        case .restoring:
          ProgressView()
        case .signedOut:
          CairnSignInForm(session: session)
        case .signedIn(let connection):
          CairnShell(connection: connection, session: session)
            .id(connection.credentials)
        }
      }
      .task { await session.restore() }
    }
  }

  /// Sign-in with a server address and a token.
  public struct CairnSignInForm: View {
    let session: CairnSession
    @State private var server = ""
    @State private var token = ""

    public init(session: CairnSession) {
      self.session = session
    }

    public var body: some View {
      NavigationStack {
        Form {
          Section {
            TextField("cairn.example.com", text: $server)
              .autocorrectionDisabled()
              .textContentType(.URL)
            SecureField("Token", text: $token)
              .textContentType(.password)
          } footer: {
            Text("A token from `cairn login` or the Cairn website. It stays in this device’s Keychain.")
          }
          Section {
            Button {
              Task { await session.signIn(server: server, token: token) }
            } label: {
              if session.isSigningIn { ProgressView() } else { Text("Sign In") }
            }
            .disabled(server.isEmpty || token.isEmpty || session.isSigningIn)
          }
          if let problem = session.problem {
            Section { Text(problem.summary).foregroundStyle(.red) }
          }
        }
        .navigationTitle("Cairn")
      }
    }
  }

  /// The signed-in app: the layout for the window's width.
  struct CairnShell: View {
    let session: CairnSession
    @State private var workspace: CairnWorkspace
    @State private var section: CairnSection = .inbox
    @AppStorage("cairn.chosenRepository") private var keptRepository = ""
    #if os(iOS)
      @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    init(connection: CairnConnection, session: CairnSession) {
      self.session = session
      // Only a repository the person chose is kept: one the app opened on
      // its own never decides the next launch.
      let kept = UserDefaults.standard.string(forKey: "cairn.chosenRepository")
      _workspace = State(initialValue: CairnWorkspace(connection: connection, repository: kept))
    }

    var body: some View {
      Group {
        if isCompact {
          CairnTabShell(workspace: workspace, session: session, section: $section)
        } else {
          CairnSplitShell(workspace: workspace, session: session, section: $section)
        }
      }
      .task { await workspace.refresh() }
      .onChange(of: workspace.chosenRepository) { _, repository in
        if let repository { keptRepository = repository }
      }
    }

    private var isCompact: Bool {
      #if os(iOS)
        sizeClass == .compact
      #else
        false
      #endif
    }
  }

  /// iPhone: one tab per section, each its own navigation stack.
  struct CairnTabShell: View {
    let workspace: CairnWorkspace
    let session: CairnSession
    @Binding var section: CairnSection

    var body: some View {
      TabView(selection: $section) {
        ForEach(CairnSection.allCases) { tab in
          Tab(tab.title, systemImage: tab.systemImage, value: tab) {
            NavigationStack {
              CairnSectionScreen(workspace: workspace, section: tab, account: session.connection?.account)
                .cairnRoutes(remote: workspace.remote, repository: workspace.repository ?? "")
            }
          }
        }
      }
    }
  }

  /// iPad: the sections and repositories in a sidebar; Requests and History
  /// get a list column and a detail column.
  struct CairnSplitShell: View {
    let workspace: CairnWorkspace
    let session: CairnSession
    @Binding var section: CairnSection
    @State private var changeset: UInt64?
    @State private var sequence: UInt64?

    var body: some View {
      NavigationSplitView {
        List(selection: sectionSelection) {
          Section {
            ForEach(CairnSection.allCases) { item in
              Label(item.title, systemImage: item.systemImage).tag(item)
            }
          }
          Section("Repositories") {
            ForEach(workspace.repositories) { repository in
              Button(repository.name) { Task { await workspace.select(repository.name) } }
                .fontWeight(repository.name == workspace.repository ? .semibold : .regular)
            }
          }
          Section {
            Button("Sign Out", role: .destructive) { session.signOut() }
          }
        }
        .navigationTitle("Cairn")
      } content: {
        NavigationStack {
          CairnSectionScreen(
            workspace: workspace, section: section, account: session.connection?.account,
            selectedChangeset: section == .inbox ? $changeset : nil,
            selectedSequence: section == .history ? $sequence : nil
          )
          .cairnRoutes(remote: workspace.remote, repository: workspace.repository ?? "")
        }
      } detail: {
        NavigationStack {
          detail
            .cairnRoutes(remote: workspace.remote, repository: workspace.repository ?? "")
        }
      }
      .onChange(of: workspace.repository) {
        changeset = nil
        sequence = nil
      }
    }

    private var sectionSelection: Binding<CairnSection?> {
      Binding(get: { section }, set: { if let new = $0 { section = new } })
    }

    @ViewBuilder private var detail: some View {
      if let repository = workspace.repository {
        switch section {
        case .inbox:
          if let changeset {
            ChangesetRoute(remote: workspace.remote, repository: repository, id: changeset).id(changeset)
          } else {
            ContentUnavailableView("No Request Selected", systemImage: "arrow.triangle.pull")
          }
        case .history:
          if let sequence {
            LandedChangeRoute(remote: workspace.remote, repository: repository, sequence: sequence).id(sequence)
          } else {
            ContentUnavailableView("No Change Selected", systemImage: "clock.arrow.circlepath")
          }
        case .code:
          ContentUnavailableView(section.title, systemImage: section.systemImage)
        }
      }
    }
  }
#endif
