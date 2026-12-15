import CairnMobileExternalFramework
import Foundation
import Testing

@MainActor
@Suite("sign-in and review")
struct SessionAndReviewTests {
  private func session(store: MemoryCredentialStore) -> CairnSession {
    CairnSession(store: store) { credentials in FakeRemote(token: credentials.token) }
  }

  @Test func aLateRefusalCannotRemoveAReplacementSession() async throws {
    let started = AsyncStream<Void>.makeStream()
    let resume = AsyncStream<Void>.makeStream()
    let store = MemoryCredentialStore(CairnCredentials(server: "https://cairn.test", token: "revoked"))
    let slow = FakeRemote(token: "revoked") {
      started.continuation.finish()
      for await _ in resume.stream {}
    }
    let session = CairnSession(store: store) { $0.token == "revoked" ? slow : FakeRemote() }
    let restore = Task { await session.restore() }
    for await _ in started.stream {}
    #expect(await session.signIn(server: "cairn.test", token: "good"))
    resume.continuation.finish()
    await restore.value
    #expect(session.connection?.account?.username == "ada")
    #expect(try store.load()?.token == "good")
    #expect(session.problem == nil)
  }

  @Test(arguments: [true, false])
  func anAbandonedSignInCannotWriteCredentials(cancel: Bool) async throws {
    let started = AsyncStream<Void>.makeStream()
    let resume = AsyncStream<Void>.makeStream()
    let store = MemoryCredentialStore()
    let slow = FakeRemote {
      started.continuation.finish()
      for await _ in resume.stream {}
    }
    let session = CairnSession(store: store) { _ in slow }
    await session.restore()
    let request = Task { await session.signIn(server: "cairn.test", token: "good") }
    for await _ in started.stream {}
    if cancel { request.cancel() } else { session.signOut() }
    resume.continuation.finish()
    #expect(await !request.value)
    #expect(!session.isSigningIn)
    #expect(session.connection == nil)
    #expect(try store.load() == nil)
  }

  @Test func aRefusedTokenIsNeitherKeptNorSignedIn() async throws {
    let store = MemoryCredentialStore()
    let session = session(store: store)
    await session.restore()
    let signedIn = await session.signIn(server: "cairn.example.com", token: "bad")
    #expect(!signedIn)
    #expect(session.connection == nil)
    #expect(session.problem?.isSignInRefused == true)
    #expect(try store.load() == nil)
  }

  @Test func anAcceptedTokenIsKeptAndRestoredNextLaunch() async throws {
    let store = MemoryCredentialStore()
    let first = session(store: store)
    await first.restore()
    #expect(await first.signIn(server: " cairn.example.com/ ", token: "good"))
    #expect(first.connection?.account?.username == "ada")
    #expect(try store.load() == CairnCredentials(server: "https://cairn.example.com", token: "good"))

    let next = session(store: store)
    await next.restore()
    #expect(next.connection?.credentials.server == "https://cairn.example.com")
    #expect(next.connection?.account?.username == "ada")
  }

  @Test func aKeptTokenTheServerNowRefusesSignsOut() async throws {
    let store = MemoryCredentialStore(CairnCredentials(server: "https://cairn.example.com", token: "revoked"))
    let session = session(store: store)
    await session.restore()
    #expect(session.connection == nil)
    #expect(try store.load() == nil)
  }

  @Test func serverAddressesGetASchemeAndLoseTrailingSlashes() {
    #expect(ServerAddress.normalized("cairn.example.com") == "https://cairn.example.com")
    #expect(ServerAddress.normalized("http://localhost:8787/") == "http://localhost:8787")
    #expect(ServerAddress.normalized("   ") == nil)
    #expect(ServerAddress.normalized("ftp://example.com") == nil)
  }

  @Test func anApprovedRequestIsFollowedUntilItLands() async {
    let remote = FakeRemote()
    let model = ChangesetModel(remote: remote, repository: "tessera", id: 7) { _ in }
    await model.load()
    #expect(model.landing == .inReview)
    #expect(model.canApprove)
    #expect(model.diff.items.count == ChangesetModel.diffPageSize)

    await model.approve()
    #expect(model.landing?.isPending == true)
    #expect(!model.canApprove)

    await model.follow()
    #expect(model.landing == .landed(sequence: 231))
    // Each look reads this one request: the queued looks and the landed one.
    #expect(await remote.count("changeset") == 1 + (await remote.queuedLooks) + 1)
    #expect(model.review?.isComplete == true)
  }

  @Test func anApprovalThatLandsAtOnceNeedsNoFollowing() async {
    let remote = FakeRemote()
    await remote.set(landsAtOnce: true)
    let model = ChangesetModel(remote: remote, repository: "tessera", id: 7) { _ in }
    await model.load()
    await model.approve()
    #expect(model.landing == .landed(sequence: 231))
    let looks = await remote.count("changeset")
    await model.follow()
    #expect(await remote.count("changeset") == looks)
  }

  @Test func followingStopsQuietlyWhenItsTaskIsCancelled() async {
    let remote = FakeRemote()
    await remote.set(queuedLooks: .max)
    let model = ChangesetModel(remote: remote, repository: "tessera", id: 7) { _ in throw CancellationError() }
    await model.load()
    await model.approve()
    await model.follow()
    #expect(model.landing?.isPending == true)
    #expect(model.problem == nil)
  }

  @Test func aCommentJoinsTheReview() async {
    let model = ChangesetModel(remote: FakeRemote(), repository: "tessera", id: 7) { _ in }
    await model.load()
    #expect(await model.comment("  looks right  ", path: "f0", line: 3))
    #expect(model.review?.comments.last?.body == "looks right")
    #expect(model.review?.comments.last?.line == 3)
    #expect(!(await model.comment("   ")))
  }

  @Test func showingAnOlderRevisionReadsItsDiffFromTheFirstFile() async {
    let remote = FakeRemote()
    let model = ChangesetModel(remote: remote, repository: "tessera", id: 7) { _ in }
    await model.load()
    await model.diff.loadMore()
    await model.show(revision: 1)
    // Revision 1 is the latest: the loaded diff stays.
    #expect(model.diff.items.count == 2 * ChangesetModel.diffPageSize)
    #expect(model.shownRevision == nil)
  }

  /// A kept repository the server no longer lists gives way to the one the
  /// person touched last.
  @Test func theWorkspacePicksARepositoryTheServerStillLists() async {
    let remote = FakeRemote()
    let connection = CairnConnection(
      credentials: CairnCredentials(server: "https://cairn.example.com", token: "good"), remote: remote, account: nil)
    let workspace = CairnWorkspace(connection: connection, repository: "gone")
    await workspace.refresh()
    #expect(workspace.repository == "tessera")
    #expect(workspace.overview?.repository.name == "tessera")
    await workspace.select("tools")
    #expect(workspace.overview?.repository.name == "tools")
  }
}
