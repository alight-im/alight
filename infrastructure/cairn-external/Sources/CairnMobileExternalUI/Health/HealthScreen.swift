#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI

  /// The server as Settings shows it: whether it answers and how fast, and
  /// the internals (release, last sequence, which member answered) behind
  /// Details. Checks again every few seconds while shown.
  public struct ServerStatusSection: View {
    let workspace: CairnWorkspace
    @State private var showsDetails = false

    public init(workspace: CairnWorkspace) {
      self.workspace = workspace
    }

    /// How often the section checks while it is shown.
    public static let interval = Duration.seconds(10)

    public var body: some View {
      Section {
        LabeledContent("Address", value: URLComponents(string: workspace.server)?.host ?? workspace.server)
        LabeledContent("Connection") {
          ServerStatusLabel(workspace: workspace)
        }
        if let health = workspace.health {
          DisclosureGroup("Details", isExpanded: $showsDetails) {
            LabeledContent("Release", value: health.version)
            LabeledContent("Last Sequence", value: "\(health.lastSequence)")
            LabeledContent("Answered By", value: health.answeredByLeader ? "\(health.member) (leader)" : health.member)
            if !health.answeredByLeader {
              LabeledContent("Leader", value: health.leader)
            }
          }
        } else if let problem = workspace.healthProblem {
          ProblemRow(problem: problem) { await workspace.checkHealth() }
        }
      } header: {
        Text("Server")
      }
      .task { await workspace.watchHealth(every: Self.interval) }
    }
  }

  /// "Connected · 42 ms", "Slow · 2.4 s", "Not answering".
  public struct ServerStatusLabel: View {
    let workspace: CairnWorkspace

    public init(workspace: CairnWorkspace) {
      self.workspace = workspace
    }

    public var body: some View {
      switch ServerCondition(workspace) {
      case .unknown:
        Text("Checking…").foregroundStyle(.secondary)
      case .up(let roundTrip):
        Label("Connected · \(roundTrip.formatted(.units(allowed: [.milliseconds, .seconds], width: .narrow)))", systemImage: "circle.fill")
          .foregroundStyle(.green)
      case .slow(let roundTrip):
        Label("Slow · \(roundTrip.formatted(.units(allowed: [.milliseconds, .seconds], width: .narrow)))", systemImage: "tortoise.fill")
          .foregroundStyle(.orange)
      case .notServing:
        Label("Not serving", systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
      case .unreachable:
        Label("Not answering", systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
      }
    }
  }

  /// A line under the title only while the server is unwell: a person never
  /// sees health while it is fine.
  public struct ServerTroubleBanner: View {
    let workspace: CairnWorkspace

    public init(workspace: CairnWorkspace) {
      self.workspace = workspace
    }

    public var body: some View {
      switch ServerCondition(workspace) {
      case .unreachable, .notServing:
        banner("Can't reach \(host). What you see may be out of date.", systemImage: "wifi.exclamationmark")
      case .slow:
        banner("\(host) is answering slowly.", systemImage: "tortoise")
      case .up, .unknown:
        EmptyView()
      }
    }

    private var host: String { URLComponents(string: workspace.server)?.host ?? workspace.server }

    private func banner(_ text: String, systemImage: String) -> some View {
      Label(text, systemImage: systemImage)
        .font(.footnote.weight(.medium))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .accessibilityAddTraits(.isStaticText)
    }
  }
#endif
