import CairnAPIExternalFramework
import SwiftUI

struct ChangesetsView: View {
  @Environment(CairnStore.self) private var store
  let repo: String
  @State private var state = "open"

  var body: some View {
    Loaded(load: { try await store.api!.get("/repos/\(encode(repo))/changesets?state=\(state)&limit=200") }) { result in
      List(result["items"]?.array ?? [], id: \.self["id"]?.label) { cs in
        NavigationLink {
          ChangesetDetailView(repo: repo, id: cs["id"]?.unsignedInteger ?? 0)
        } label: {
          VStack(alignment: .leading) {
            Text(cs["title"]?.string ?? "").font(.headline)
            Text("#\(cs["id"]?.label ?? "") · \(cs["stateLabel"]?.string ?? "") · \(cs["author"]?.string ?? "")")
              .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    }
    .id(state)
    .navigationTitle(repo)
    .toolbar {
      Picker("State", selection: $state) {
        ForEach(["open", "review", "queued", "waiting", "blocked", "conflicted", "landed", "all"], id: \.self) { Text($0.capitalized) }
      }
    }
  }
}

struct ChangesetDetailView: View {
  @Environment(CairnStore.self) private var store
  let repo: String
  let id: UInt64
  @State private var outcome: String?
  @State private var reload = 0

  private var base: String { "/repos/\(encode(repo))/changesets/\(id)" }

  var body: some View {
    Loaded(load: { try await store.api!.get(base + "/diff") }) { diff in
      List {
        if let outcome { Section { Text(outcome) } }
        ForEach(diff["files"]?.array ?? [], id: \.self["path"]?.label) { file in
          Section(file["path"]?.string ?? "") {
            if let patch = file["patch"]?.string {
              ScrollView(.horizontal) {
                Text(patch).font(.system(.caption, design: .monospaced))
              }
            } else {
              Text("Binary or large file").foregroundStyle(.secondary)
            }
          }
        }
      }
    }
    .id(reload)
    .navigationTitle("#\(id)")
    .toolbar { Button("Approve", action: approve) }
  }

  private func approve() {
    Task {
      do {
        let r = try await store.api!.post(base + "/approve", body: .object(["paths": .array([])]))
        let landed = (r["landed"]?.array ?? []).map { "#\($0["changeset"]?.label ?? "") \($0["result"]?.string ?? "")" }
        outcome = "Approved: \(r["coverage"]?["covered"]?.label ?? "?") files covered. " + landed.joined(separator: ", ")
        reload += 1
      } catch {
        outcome = "Approve failed: \(error)"
      }
    }
  }
}
