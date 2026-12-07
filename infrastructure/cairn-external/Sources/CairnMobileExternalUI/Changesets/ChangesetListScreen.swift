#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI

  extension ChangesetFilter {
    /// The filter's name in the picker.
    public var title: String {
      switch self {
      case .open: "Open"
      case .review: "In Review"
      case .queued: "Queued"
      case .waiting: "Waiting"
      case .blocked: "Blocked"
      case .conflicted: "Conflicted"
      case .landed: "Landed"
      case .abandoned: "Abandoned"
      case .all: "All"
      }
    }
  }

  extension ChangesetState {
    /// The symbol that marks the state in rows and headers.
    public var systemImage: String {
      switch self {
      case .review: "eye"
      case .queued: "tray.and.arrow.down"
      case .landed: "checkmark.circle.fill"
      case .conflicted: "exclamationmark.triangle.fill"
      case .abandoned: "xmark.circle"
      }
    }

    /// The color the state is drawn in.
    public var tint: Color {
      switch self {
      case .review: .blue
      case .queued: .orange
      case .landed: .green
      case .conflicted: .red
      case .abandoned: .secondary
      }
    }
  }

  /// A repository's requests under a filter, paged as the person scrolls.
  /// With `selection`, rows select (the iPad's detail column); without, they
  /// push the request.
  public struct ChangesetListScreen: View {
    let model: ChangesetListModel
    let selection: Binding<UInt64?>?

    public init(model: ChangesetListModel, selection: Binding<UInt64?>? = nil) {
      self.model = model
      self.selection = selection
    }

    public var body: some View {
      List(selection: selection) {
        PagedRows(model.changesets) { changeset in
          if selection == nil {
            NavigationLink(value: CairnRoute.changeset(changeset.id)) { ChangesetRow(changeset: changeset) }
          } else {
            ChangesetRow(changeset: changeset).tag(changeset.id)
          }
        }
      }
      .overlay {
        if model.changesets.hasLoaded, model.changesets.items.isEmpty, model.changesets.problem == nil {
          EmptyListState(
            title: "No \(model.filter.title) Requests", systemImage: "arrow.triangle.pull",
            text: "Requests pushed to \(model.repository) show here.")
        }
      }
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Menu {
            Picker("Show", selection: filterBinding) {
              ForEach(ChangesetFilter.allCases) { filter in Text(filter.title).tag(filter) }
            }
          } label: {
            Label(model.filter.title, systemImage: "line.3.horizontal.decrease.circle")
          }
        }
      }
      .refreshable { await model.changesets.reload() }
      .task { if !model.changesets.hasLoaded { await model.changesets.reload() } }
    }

    private var filterBinding: Binding<ChangesetFilter> {
      Binding(get: { model.filter }, set: { filter in Task { await model.show(filter) } })
    }
  }

  /// One request in a list: its title, number, author and where it stands.
  public struct ChangesetRow: View {
    let changeset: ChangesetSummary

    public init(changeset: ChangesetSummary) {
      self.changeset = changeset
    }

    public var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(changeset.title)
          .font(.body.weight(.medium))
          .lineLimit(2)
        HStack(spacing: 6) {
          Image(systemName: changeset.state.systemImage)
            .foregroundStyle(changeset.state.tint)
          Text("#\(changeset.id)")
            .monospacedDigit()
          Text(changeset.author)
          Text(changeset.stateLabel)
            .lineLimit(1)
          Spacer(minLength: 0)
          Text(changeset.updatedAt.relative)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .padding(.vertical, 2)
      .accessibilityElement(children: .combine)
    }
  }
#endif
