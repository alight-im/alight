import CairnAPIExternalFramework
import SwiftUI

/// Cairn's root view: sign in, then repositories, changesets and review.
public struct CairnRootView: View {
  @State private var store = CairnStore()

  public init() {}

  public var body: some View {
    if store.api != nil {
      RepositoriesView().environment(store)
    } else {
      SignInView().environment(store)
    }
  }
}

struct SignInView: View {
  @Environment(CairnStore.self) private var store
  @State private var server = ""
  @State private var token = ""

  var body: some View {
    NavigationStack {
      Form {
        TextField("Server", text: $server).autocorrectionDisabled()
        SecureField("Token", text: $token)
        Button("Sign In") { store.signIn(server: server, token: token) }
          .disabled(server.isEmpty || token.isEmpty)
        if let error = store.error { Text(error).foregroundStyle(.red) }
      }
      .navigationTitle("Cairn")
      .onAppear { server = store.server }
    }
  }
}

/// Loads one JSON response and shows it, with pull to refresh and errors.
struct Loaded<Content: View>: View {
  let load: () async throws -> JSONValue
  @ViewBuilder let content: (JSONValue) -> Content
  @State private var value: JSONValue?
  @State private var error: String?

  var body: some View {
    Group {
      if let value { content(value) }
      else if let error { ContentUnavailableView("Couldn’t Load", systemImage: "exclamationmark.triangle", description: Text(error)) }
      else { ProgressView() }
    }
    .task { await refresh() }
    .refreshable { await refresh() }
  }

  private func refresh() async {
    do { value = try await load(); error = nil } catch { self.error = "\(error)" }
  }
}

struct RepositoriesView: View {
  @Environment(CairnStore.self) private var store

  var body: some View {
    NavigationStack {
      Loaded(load: { try await store.api!.get("/repos") }) { result in
        List(result["items"]?.array ?? [], id: \.label.hashValue) { repo in
          let name = repo["name"]?.string ?? ""
          NavigationLink(value: name) {
            LabeledContent(name, value: "main \(repo["main"]?.label ?? "")")
          }
        }
      }
      .navigationTitle("Repositories")
      .navigationDestination(for: String.self) { ChangesetsView(repo: $0) }
      .toolbar { Button("Sign Out") { store.signOut() } }
    }
  }
}
