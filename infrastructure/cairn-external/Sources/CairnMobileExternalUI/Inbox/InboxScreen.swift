#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI
  #if os(iOS)
    import UIKit
  #elseif os(macOS)
    import AppKit
  #endif

  /// The app's first screen: what needs the person in the repository.
  /// Others' requests waiting for their review come first (swipe to
  /// approve), then their own requests in play, then the last few landed
  /// changes; the full request list is one row away.
  public struct InboxScreen: View {
    let model: InboxModel
    let selection: Binding<UInt64?>?

    /// The inbox; with `selection`, rows select (the iPad's detail column)
    /// instead of pushing.
    public init(model: InboxModel, selection: Binding<UInt64?>? = nil) {
      self.model = model
      self.selection = selection
    }

    public var body: some View {
      Group {
        if !model.hasLoaded, let problem = model.loadProblem {
          ContentUnavailableView {
            Label("Couldn't Load \(model.repository)", systemImage: "exclamationmark.triangle")
          } description: {
            Text(problem.summary)
          } actions: {
            Button("Try Again") { Task { await model.reload() } }
          }
        } else if !model.hasLoaded {
          ProgressView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          list
        }
      }
      .refreshable { await model.reload() }
      .task { if !model.hasLoaded { await model.reload() } }
    }

    private var list: some View {
      List(selection: selection) {
        if model.isCaughtUp {
          Section {
            VStack(alignment: .leading, spacing: 4) {
              Label("You're all caught up", systemImage: "checkmark.circle")
                .font(.headline)
              Text("Nothing waits for your review, and none of your requests are open.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
          }
        }
        if !model.toReview.items.isEmpty {
          Section("Needs Your Review") {
            PagedRows(model.toReview) { changeset in
              row(changeset, approved: model.hasApproved(changeset))
                .swipeActions(edge: .trailing) {
                  if !model.hasApproved(changeset) {
                    Button("Approve", systemImage: "checkmark") {
                      Task { await model.approve(changeset) }
                    }
                    .tint(.green)
                  }
                }
            }
          }
        }
        if !model.own.items.isEmpty {
          Section("Your Requests") {
            PagedRows(model.own) { changeset in row(changeset, approved: false) }
          }
        }
        Section {
          NavigationLink(value: CairnRoute.allRequests) {
            Label("All Requests", systemImage: "tray.2")
          }
        }
        if !model.landed.items.isEmpty {
          Section {
            ForEach(model.landed.items.prefix(InboxModel.landedShown)) { entry in
              NavigationLink(value: CairnRoute.landedChange(entry.sequence)) {
                HistoryRow(entry: entry)
              }
            }
          } header: {
            Text("Recently Landed")
          }
        }
      }
      .sensoryFeedback(.success, trigger: model.toReview.items.filter(model.hasApproved).count)
    }

    @ViewBuilder private func row(_ changeset: ChangesetSummary, approved: Bool) -> some View {
      let content = InboxRequestRow(changeset: changeset, approved: approved)
        .contextMenu {
          Button("Copy Number", systemImage: "number") { copy("#\(changeset.id)") }
          Button("Copy Title", systemImage: "doc.on.doc") { copy(changeset.title) }
        }
      if selection == nil {
        NavigationLink(value: CairnRoute.changeset(changeset.id)) { content }
      } else {
        content.tag(changeset.id)
      }
    }
  }

  /// A request as the inbox lists it: its title first, then who, where it
  /// stands and when, and its approval.
  struct InboxRequestRow: View {
    let changeset: ChangesetSummary
    let approved: Bool

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(changeset.title)
          .font(.body.weight(.medium))
          .lineLimit(2)
        HStack(spacing: 6) {
          Label(changeset.stateLabel.capitalized, systemImage: changeset.state.systemImage)
            .labelStyle(.titleAndIcon)
            .foregroundStyle(changeset.state.tint)
            .lineLimit(1)
          Text("·")
          Text(changeset.author)
          Spacer(minLength: 4)
          if approved {
            Label("Approved", systemImage: "checkmark.seal.fill")
              .labelStyle(.iconOnly)
              .foregroundStyle(.green)
          } else if let approval = changeset.approval, approval.paths > 0 {
            Gauge(value: Double(approval.covered), in: 0...Double(approval.paths)) {}
              .gaugeStyle(.accessoryCircularCapacity)
              .scaleEffect(0.45)
              .frame(width: 24, height: 24)
              .accessibilityLabel("\(approval.covered) of \(approval.paths) files approved")
          }
          Text(changeset.updatedAt.relative)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .padding(.vertical, 2)
      .accessibilityElement(children: .combine)
    }
  }

  @MainActor func copy(_ text: String) {
    #if os(iOS)
      UIPasteboard.general.string = text
    #elseif os(macOS)
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    #endif
  }
#endif
