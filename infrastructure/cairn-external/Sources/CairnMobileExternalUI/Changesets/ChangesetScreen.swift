#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI

  /// One request, read like a Mail message: its title, author and state;
  /// the files and diffs of the shown revision, paged a few files at a time
  /// (a revision picker only when there are several); then the review and
  /// conversation. Approve is the one primary action, in the bar, when the
  /// person may approve. A queued request is followed until it lands.
  public struct ChangesetScreen: View {
    let model: ChangesetModel
    @State private var draft = ""

    public init(model: ChangesetModel) {
      self.model = model
    }

    public var body: some View {
      List {
        if let detail = model.detail {
          ChangesetHeader(detail: detail, landing: model.landing, notices: model.notices)
          if detail.revisions.count > 1 { revisionsSection(detail) }
          diffSection
          reviewSection
        } else if let problem = model.problem {
          ProblemRow(problem: problem) { await model.load() }
        } else {
          HStack {
            Spacer()
            ProgressView()
            Spacer()
          }
        }
      }
      .navigationTitle("Request #\(model.id)")
      #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
      #endif
      // The one thing to do here, when the person may do it: approve the
      // shown revision. It is the screen's primary action, in the bar.
      .toolbar {
        if model.canApprove {
          ToolbarItem(placement: .primaryAction) {
            Button(model.isApproving ? "Approving…" : "Approve", systemImage: "checkmark.seal") {
              Task { await model.approve() }
            }
            .disabled(model.isApproving)
          }
        }
      }
      .sensoryFeedback(.success, trigger: model.isApproving) { wasApproving, isApproving in wasApproving && !isApproving }
      .refreshable { await model.load() }
      .task { if model.detail == nil { await model.load() } }
      // While it is queued, watch it land; a new landing state restarts it.
      .task(id: model.landing) { await model.follow() }
    }

    @ViewBuilder private var reviewSection: some View {
      if let review = model.review {
        Section("Review and Conversation") {
          if let harmony = review.harmony {
            HarmonyReviewRow(review: harmony)
          }
          LabeledContent("Approvals") {
            Text(approvalText(review))
          }
          ForEach(review.approvals.filter { !$0.isWithdrawn }) { approval in
            Label(
              "\(approval.approver) approved revision \(approval.revision)",
              systemImage: "checkmark.seal")
            .font(.callout)
          }
          ForEach(review.comments) { comment in
            CommentRow(comment: comment)
          }
          HStack {
            TextField("Comment", text: $draft, axis: .vertical)
              .lineLimit(1...5)
            Button("Send") {
              Task { if await model.comment(draft) { draft = "" } }
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isCommenting)
          }
          if let problem = model.problem {
            ProblemRow(problem: problem) { await model.load() }
          }
        }
      }
    }

    private func approvalText(_ review: ReviewState) -> String {
      let covered = review.paths.filter { !$0.approvedBy.isEmpty }.count
      return review.isComplete ? "Complete" : "\(covered) of \(review.paths.count) paths"
    }

    private func revisionsSection(_ detail: ChangesetDetail) -> some View {
      Section("Revisions") {
        Picker("Diff of", selection: revisionBinding(detail)) {
          ForEach(detail.revisions.reversed()) { revision in
            Text("Revision \(revision.number) · \(revision.kind.rawValue) on \(revision.base)")
              .tag(revision.number)
          }
        }
      }
    }

    private func revisionBinding(_ detail: ChangesetDetail) -> Binding<UInt64> {
      Binding(
        get: { model.shownRevision ?? detail.summary.revisionCount },
        set: { revision in Task { await model.show(revision: revision) } })
    }

    private var diffSection: some View {
      Section("Files") {
        PagedRows(model.diff) { file in
          DiffFileView(file: file)
        }
      }
    }
  }

  /// The top of a request: title, state, author, description and how far
  /// it is on its way to main.
  struct ChangesetHeader: View {
    let detail: ChangesetDetail
    let landing: LandingStatus?
    let notices: [String]

    var body: some View {
      Section {
        VStack(alignment: .leading, spacing: 8) {
          Text(detail.summary.title)
            .font(.title3.weight(.semibold))
          Label(detail.summary.stateLabel, systemImage: detail.summary.state.systemImage)
            .foregroundStyle(detail.summary.state.tint)
            .font(.callout.weight(.medium))
          Text("\(detail.summary.author) · updated \(detail.summary.updatedAt.relative)")
            .font(.caption)
            .foregroundStyle(.secondary)
          if !detail.summary.description.isEmpty {
            Text(detail.summary.description)
              .font(.callout)
          }
        }
        .padding(.vertical, 4)
        if let landing {
          LandingRow(landing: landing)
        }
        ForEach(notices, id: \.self) { notice in
          Label(notice, systemImage: "info.circle")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  /// Where the request is on its way to main, live while it is queued.
  public struct LandingRow: View {
    let landing: LandingStatus

    public init(landing: LandingStatus) {
      self.landing = landing
    }

    public var body: some View {
      switch landing {
      case .inReview:
        Label("Waiting for review", systemImage: "eye")
      case .queued(let label):
        HStack {
          ProgressView()
          Text("Landing: \(label)")
        }
      case .landed(let sequence):
        Label("Landed as \(sequence)", systemImage: "checkmark.circle.fill")
          .foregroundStyle(.green)
      case .conflicted(let task):
        Label(
          task.map { "Conflicted with main; task \($0) resolves it" } ?? "Conflicted with main",
          systemImage: "exclamationmark.triangle.fill"
        )
        .foregroundStyle(.red)
      case .abandoned:
        Label("Abandoned", systemImage: "xmark.circle")
          .foregroundStyle(.secondary)
      }
    }
  }

  /// Harmony's review: its state, summary and findings.
  struct HarmonyReviewRow: View {
    let review: HarmonyReview

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        Label("Harmony: \(stateText)", systemImage: stateImage)
          .font(.callout.weight(.medium))
          .foregroundStyle(review.state == .changesRequested ? .red : .primary)
        if !review.summary.isEmpty {
          Text(review.summary)
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        ForEach(Array(review.findings.enumerated()), id: \.offset) { _, finding in
          VStack(alignment: .leading, spacing: 2) {
            if let path = finding.path {
              Text(finding.line.map { "\(path):\($0)" } ?? path)
                .font(.caption.monospaced())
            }
            Text(finding.body)
              .font(.caption)
          }
        }
      }
    }

    private var stateText: String {
      switch review.state {
      case .pending: "waiting"
      case .running: "reviewing"
      case .approved: "approved"
      case .changesRequested: "changes requested"
      case .failed: "could not review; retrying"
      }
    }

    private var stateImage: String {
      switch review.state {
      case .pending, .running: "hourglass"
      case .approved: "checkmark.seal"
      case .changesRequested: "exclamationmark.bubble"
      case .failed: "arrow.clockwise"
      }
    }
  }

  /// One review comment.
  struct CommentRow: View {
    let comment: ReviewComment

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(comment.author).font(.caption.weight(.semibold))
          if let path = comment.path {
            Text(comment.line.map { "\(path):\($0)" } ?? path)
              .font(.caption.monospaced())
              .lineLimit(1)
              .truncationMode(.middle)
          }
          Spacer()
          if comment.isResolved {
            Image(systemName: "checkmark.circle").foregroundStyle(.green)
          }
        }
        .foregroundStyle(.secondary)
        Text(comment.body)
          .font(.callout)
      }
    }
  }
#endif
