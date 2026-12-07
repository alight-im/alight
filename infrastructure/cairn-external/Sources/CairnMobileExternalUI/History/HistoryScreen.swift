#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI

  /// A repository's landed changes, newest first, paged as the person
  /// scrolls. With `selection`, rows select (the iPad's detail column);
  /// without, they push the change.
  public struct HistoryScreen: View {
    let model: HistoryModel
    let selection: Binding<UInt64?>?

    public init(model: HistoryModel, selection: Binding<UInt64?>? = nil) {
      self.model = model
      self.selection = selection
    }

    public var body: some View {
      List(selection: selection) {
        PagedRows(model.entries) { entry in
          if selection == nil {
            NavigationLink(value: CairnRoute.landedChange(entry.sequence)) { HistoryRow(entry: entry) }
          } else {
            HistoryRow(entry: entry).tag(entry.sequence)
          }
        }
      }
      .overlay {
        if model.entries.hasLoaded, model.entries.items.isEmpty, model.entries.problem == nil {
          EmptyListState(title: "No History", systemImage: "clock", text: "Nothing has landed in \(model.repository) yet.")
        }
      }
      .refreshable { await model.entries.reload() }
      .task { if !model.entries.hasLoaded { await model.entries.reload() } }
    }
  }

  /// One landed change: its sequence, title, author and when it landed.
  public struct HistoryRow: View {
    let entry: HistoryEntry

    public init(entry: HistoryEntry) {
      self.entry = entry
    }

    public var body: some View {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Text("\(entry.sequence)")
          .font(.caption.monospacedDigit().weight(.semibold))
          .foregroundStyle(.secondary)
          .frame(minWidth: 44, alignment: .trailing)
        VStack(alignment: .leading, spacing: 3) {
          if let change = entry.change {
            Text(change.title).lineLimit(2)
            Text("\(change.author) · #\(change.changeset) · \(change.fileCount) files · \(entry.landedAt.relative)")
              .font(.caption)
              .foregroundStyle(.secondary)
          } else {
            Text("Hidden change").foregroundStyle(.secondary)
            Text(entry.landedAt.relative).font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      .accessibilityElement(children: .combine)
    }
  }

  /// One landed change: who wrote and approved it, and the files it touched,
  /// paged. The snapshot it made can be browsed from here.
  public struct LandedChangeScreen: View {
    let model: LandedChangeModel

    public init(model: LandedChangeModel) {
      self.model = model
    }

    public var body: some View {
      List {
        if let entry = model.entry {
          Section {
            if let change = entry.change {
              VStack(alignment: .leading, spacing: 6) {
                Text(change.title).font(.title3.weight(.semibold))
                Text("\(change.author) · landed \(entry.landedAt.relative)")
                  .font(.caption)
                  .foregroundStyle(.secondary)
                if !change.approvers.isEmpty {
                  Text("Approved by \(change.approvers.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
              }
              NavigationLink(value: CairnRoute.changeset(change.changeset)) {
                Label("Request #\(change.changeset)", systemImage: "arrow.triangle.pull")
              }
            }
            NavigationLink(value: CairnRoute.folder(path: "", at: model.sequence)) {
              Label("Browse files at \(model.sequence)", systemImage: "folder")
            }
          }
        }
        Section("Files") {
          PagedRows(model.files) { file in
            NavigationLink(value: CairnRoute.file(path: file.path, at: model.sequence)) {
              ChangedFileRow(file: file)
            }
            .disabled(file.change == .deleted)
          }
        }
      }
      .navigationTitle("\(model.sequence)")
      .refreshable { await model.files.reload() }
      .task { if !model.files.hasLoaded { await model.files.reload() } }
    }
  }

  /// A file a change touched, marked added, deleted or modified.
  struct ChangedFileRow: View {
    let file: ChangedFile

    var body: some View {
      HStack(spacing: 8) {
        Image(systemName: icon).foregroundStyle(tint)
        Text(file.path)
          .font(.callout.monospaced())
          .lineLimit(2)
          .truncationMode(.head)
      }
    }

    private var icon: String {
      switch file.change {
      case .added: "plus.square"
      case .deleted: "minus.square"
      case .modified: "pencil"
      }
    }

    private var tint: Color {
      switch file.change {
      case .added: .green
      case .deleted: .red
      case .modified: .orange
      }
    }
  }
#endif
