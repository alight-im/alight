#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI

  /// One folder of a repository at main or at a sequence, paged as the
  /// person scrolls. Folders and files push their own screens.
  public struct FolderScreen: View {
    let model: FolderModel

    public init(model: FolderModel) {
      self.model = model
    }

    public var body: some View {
      List {
        Section {
          PagedRows(model.entries) { entry in
            let path = entry.path(in: model.path)
            NavigationLink(value: entry.kind == .folder
              ? CairnRoute.folder(path: path, at: model.sequence)
              : CairnRoute.file(path: path, at: model.sequence)
            ) {
              FolderEntryRow(entry: entry)
            }
          }
        } header: {
          if let sequence = model.sequence {
            Text(model.requestedSequence == nil ? "At main (\(sequence))" : "At sequence \(sequence)")
          }
        }
      }
      .overlay {
        if model.entries.hasLoaded, model.entries.items.isEmpty, model.entries.problem == nil {
          EmptyListState(title: "Empty Folder", systemImage: "folder", text: "Nothing here at this sequence.")
        }
      }
      .navigationTitle(model.path.isEmpty ? model.repository : String(model.path.split(separator: "/").last ?? ""))
      .refreshable { await model.entries.reload() }
      .task { if !model.entries.hasLoaded { await model.entries.reload() } }
    }
  }

  /// A folder member: its icon, name and size.
  struct FolderEntryRow: View {
    let entry: FolderEntry

    var body: some View {
      HStack(spacing: 10) {
        Image(systemName: icon)
          .foregroundStyle(entry.kind == .folder ? Color.accentColor : .secondary)
          .frame(width: 22)
        Text(entry.name)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 4)
        if let size = entry.size {
          Text(size.byteCount)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      }
    }

    private var icon: String {
      switch entry.kind {
      case .folder: "folder.fill"
      case .link: "link"
      case .file: entry.isExecutable ? "terminal" : "doc.text"
      }
    }
  }

  /// A file's lines, read a page at a time as the person scrolls.
  public struct FileScreen: View {
    let model: FileModel

    public init(model: FileModel) {
      self.model = model
    }

    public var body: some View {
      Group {
        if model.isBinary {
          ContentUnavailableView(
            "Not Shown as Text", systemImage: "doc",
            description: Text(model.size.map { "A binary or large file of \($0.byteCount)." } ?? "A binary file."))
        } else if let problem = model.problem, model.lines.isEmpty {
          List { ProblemRow(problem: problem) { await model.reload() } }
        } else {
          ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(Array(model.lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                  Text("\(index + 1)")
                    .frame(minWidth: 40, alignment: .trailing)
                    .foregroundStyle(.tertiary)
                  Text(line).fixedSize()
                }
                .font(.caption.monospaced())
                .task { if index >= model.lines.count - 50 { await model.loadMore() } }
              }
              if model.isLoading { ProgressView().padding() }
            }
            .padding(8)
          }
        }
      }
      .navigationTitle(String(model.path.split(separator: "/").last ?? ""))
      .task { if model.totalLines == nil { await model.reload() } }
    }
  }
#endif
