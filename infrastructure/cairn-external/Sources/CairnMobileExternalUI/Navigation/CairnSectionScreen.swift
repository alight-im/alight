#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI

  /// One section's page for the browsed repository, the same on iPhone and
  /// iPad, titled with the repository; the title's menu switches it. On
  /// iPad the Inbox and History lists drive the detail column through the
  /// selections; on iPhone those are nil and rows push.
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
        if let repository = workspace.repository {
          Group {
            switch section {
            case .inbox:
              InboxSection(
                remote: workspace.remote, repository: repository, person: account?.username ?? "",
                selection: selectedChangeset)
            case .code:
              FilesSection(remote: workspace.remote, repository: repository, main: workspace.overview?.repository.main)
            case .history:
              HistorySection(remote: workspace.remote, repository: repository, selection: selectedSequence)
            }
          }
          .id(repository)
        } else if workspace.needsRepositoryChoice {
          RepositoryPicker(workspace: workspace)
        } else if workspace.hasLoadedRepositories {
          ContentUnavailableView(
            "No Repositories", systemImage: "externaldrive",
            description: Text("This account can't read any repository on \(workspace.server). Ask an owner to share one with you."))
        } else if let problem = workspace.problem {
          ContentUnavailableView {
            Label("Couldn't Load Repositories", systemImage: "exclamationmark.triangle")
          } description: {
            Text(problem.summary)
          } actions: {
            Button("Try Again") { Task { await workspace.refresh() } }
          }
        } else {
          ProgressView()
        }
      }
      .navigationTitle(workspace.repository ?? section.title)
      .toolbarTitleMenu {
        if workspace.repository != nil { RepositoryMenuItems(workspace: workspace) }
      }
    }
  }

  /// The repositories to choose from, when the person has several and none
  /// stands out: the ones they touched first.
  public struct RepositoryPicker: View {
    let workspace: CairnWorkspace

    public init(workspace: CairnWorkspace) {
      self.workspace = workspace
    }

    public var body: some View {
      List {
        Section {
          ForEach(RepositoryChoice.ordered(workspace.repositories)) { repository in
            Button {
              Task { await workspace.select(repository.name) }
            } label: {
              VStack(alignment: .leading, spacing: 2) {
                Text(repository.name).font(.body.weight(.medium))
                if !repository.description.isEmpty {
                  Text(repository.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
              }
            }
            .foregroundStyle(.primary)
          }
        } header: {
          Text("Choose a Repository")
        } footer: {
          Text("Cairn opens this one from now on. Switch from the title at any time.")
        }
      }
    }
  }

  /// The repository switcher, as the navigation title's menu: the ones the
  /// person touched first, then the rest by name.
  public struct RepositoryMenuItems: View {
    let workspace: CairnWorkspace

    public init(workspace: CairnWorkspace) {
      self.workspace = workspace
    }

    public var body: some View {
      ForEach(RepositoryChoice.ordered(workspace.repositories)) { repository in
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
    }
  }

  struct InboxSection: View {
    @State private var model: InboxModel
    let selection: Binding<UInt64?>?
    @Environment(\.cairnProblemReporter) private var reporter

    init(remote: any CairnRemote, repository: String, person: String, selection: Binding<UInt64?>?) {
      _model = State(initialValue: InboxModel(remote: remote, repository: repository, person: person))
      self.selection = selection
    }

    var body: some View {
      InboxScreen(model: model, selection: selection)
        .onChange(of: model.problem?.summary) { _, _ in
          if let problem = model.problem { reporter?.report(problem) }
        }
    }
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
        .safeAreaInset(edge: .top) {
          if let sequence {
            HStack {
              Label("Files as of \(sequence)", systemImage: "clock.arrow.circlepath")
                .font(.footnote.weight(.medium))
              Spacer()
              Button("Back to Main") { self.sequence = nil }
                .font(.footnote.weight(.semibold))
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
          }
        }
        .toolbar {
          ToolbarItem(placement: .primaryAction) {
            Menu {
              Button("Browse at Sequence…", systemImage: "number") {
                typed = sequence.map(String.init) ?? ""
                choosing = true
              }
            } label: {
              Label("More", systemImage: "ellipsis")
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
