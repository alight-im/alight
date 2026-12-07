#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI

  /// One section's page for the browsed repository, the same on iPhone and
  /// iPad. On iPad the Requests and History lists drive the detail column
  /// through the selections; on iPhone those are nil and rows push.
  public struct CairnSectionScreen: View {
    let workspace: CairnWorkspace
    let section: CairnSection
    let account: CairnAccount?
    let selectedChangeset: Binding<UInt64?>?
    let selectedSequence: Binding<UInt64?>?

    public init(
      workspace: CairnWorkspace, section: CairnSection, account: CairnAccount?,
      selectedChangeset: Binding<UInt64?>? = nil, selectedSequence: Binding<UInt64?>? = nil
    ) {
      self.workspace = workspace
      self.section = section
      self.account = account
      self.selectedChangeset = selectedChangeset
      self.selectedSequence = selectedSequence
    }

    public var body: some View {
      Group {
        if section == .health {
          HealthScreen(workspace: workspace, account: account)
        } else if let repository = workspace.repository {
          Group {
            switch section {
            case .requests:
              RequestsSection(remote: workspace.remote, repository: repository, selection: selectedChangeset)
            case .files:
              FilesSection(remote: workspace.remote, repository: repository, main: workspace.overview?.repository.main)
            case .history:
              HistorySection(remote: workspace.remote, repository: repository, selection: selectedSequence)
            case .health:
              EmptyView()
            }
          }
          .id(repository)
        } else if workspace.hasLoadedRepositories {
          ContentUnavailableView(
            "No Repositories", systemImage: "externaldrive",
            description: Text("This account cannot read any repository on \(workspace.server)."))
        } else {
          ProgressView()
        }
      }
      .navigationTitle(section == .health ? section.title : workspace.repository ?? section.title)
    }
  }

  /// The browsed repository, and the menu that picks another.
  public struct RepositoryMenu: View {
    let workspace: CairnWorkspace

    public init(workspace: CairnWorkspace) {
      self.workspace = workspace
    }

    public var body: some View {
      Menu {
        ForEach(workspace.repositories) { repository in
          Button {
            Task { await workspace.select(repository.name) }
          } label: {
            if repository.name == workspace.repository {
              Label(repository.name, systemImage: "checkmark")
            } else {
              Text(repository.name)
            }
          }
        }
      } label: {
        Label(workspace.repository ?? "Repository", systemImage: "externaldrive")
      }
      .disabled(workspace.repositories.isEmpty)
    }
  }

  struct RequestsSection: View {
    @State private var model: ChangesetListModel
    let selection: Binding<UInt64?>?

    init(remote: any CairnRemote, repository: String, selection: Binding<UInt64?>?) {
      _model = State(initialValue: ChangesetListModel(remote: remote, repository: repository))
      self.selection = selection
    }

    var body: some View { ChangesetListScreen(model: model, selection: selection) }
  }

  struct HistorySection: View {
    @State private var model: HistoryModel
    let selection: Binding<UInt64?>?

    init(remote: any CairnRemote, repository: String, selection: Binding<UInt64?>?) {
      _model = State(initialValue: HistoryModel(remote: remote, repository: repository))
      self.selection = selection
    }

    var body: some View { HistoryScreen(model: model, selection: selection) }
  }

  /// The repository's root folder at main or at a chosen sequence.
  struct FilesSection: View {
    let remote: any CairnRemote
    let repository: String
    let main: UInt64?
    @State private var sequence: UInt64?
    @State private var choosing = false
    @State private var typed = ""

    init(remote: any CairnRemote, repository: String, main: UInt64?) {
      self.remote = remote
      self.repository = repository
      self.main = main
    }

    var body: some View {
      FolderRoute(remote: remote, repository: repository, path: "", sequence: sequence)
        .id(sequence)
        .toolbar {
          ToolbarItem(placement: .primaryAction) {
            Menu {
              Button("At Main", systemImage: "arrow.up.to.line") { sequence = nil }
              Button("At a Sequence…", systemImage: "number") {
                typed = sequence.map(String.init) ?? ""
                choosing = true
              }
            } label: {
              Label(sequence.map { "At \($0)" } ?? "At Main", systemImage: "clock")
            }
          }
        }
        .alert("Browse at a Sequence", isPresented: $choosing) {
          TextField(main.map { "1 to \($0)" } ?? "Sequence", text: $typed)
          Button("Browse") { sequence = UInt64(typed.trimmingCharacters(in: .whitespaces)) }
          Button("Cancel", role: .cancel) {}
        } message: {
          Text("Files as they were once that sequence landed.")
        }
    }
  }
#endif
