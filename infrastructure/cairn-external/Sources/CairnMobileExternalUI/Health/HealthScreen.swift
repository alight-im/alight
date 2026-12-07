#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI

  /// The server: whether it answers, how fast, its release and group, and
  /// the browsed repository's queue at a glance. Checks again every few
  /// seconds while shown.
  public struct HealthScreen: View {
    let workspace: CairnWorkspace
    let account: CairnAccount?

    public init(workspace: CairnWorkspace, account: CairnAccount?) {
      self.workspace = workspace
      self.account = account
    }

    /// How often the screen checks while it is shown.
    public static let interval = Duration.seconds(10)

    public var body: some View {
      List {
        Section("Server") {
          LabeledContent("Address", value: workspace.server)
          if let account {
            LabeledContent("Signed in as", value: account.username)
          }
          if let health = workspace.health {
            LabeledContent("Status") {
              Label(health.isServing ? "Serving" : "Not serving", systemImage: "circle.fill")
                .foregroundStyle(health.isServing ? .green : .red)
            }
            LabeledContent("Round trip", value: health.roundTrip.formatted(.units(allowed: [.milliseconds])))
            LabeledContent("Release", value: health.version)
            LabeledContent("Last sequence", value: "\(health.lastSequence)")
            LabeledContent("Answered by", value: health.answeredByLeader ? "\(health.member) (leader)" : health.member)
            if !health.answeredByLeader {
              LabeledContent("Leader", value: health.leader)
            }
          } else if let problem = workspace.healthProblem {
            ProblemRow(problem: problem) { await workspace.checkHealth() }
          } else {
            ProgressView()
          }
        }
        if let overview = workspace.overview {
          Section(overview.repository.name) {
            LabeledContent("Main", value: "\(overview.repository.main)")
            LabeledContent("In review", value: "\(overview.inReview)")
            LabeledContent("Queued", value: "\(overview.queued)")
            LabeledContent("Waiting", value: "\(overview.waiting)")
            LabeledContent("Blocked", value: "\(overview.blocked)")
            LabeledContent("Conflicted", value: "\(overview.conflicted)")
            LabeledContent("Open tasks", value: "\(overview.openTasks)")
          }
        }
      }
      .refreshable {
        await workspace.checkHealth()
        await workspace.refreshOverview()
      }
      .task { await workspace.watchHealth(every: Self.interval) }
    }
  }
#endif
