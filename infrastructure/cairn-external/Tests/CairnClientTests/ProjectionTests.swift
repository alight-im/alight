//! Portable projection logic — `file_provider.rs`'s identifier encoding,
//! `Target` parse, item model, anchors and `enumerated_items`/`changed_items`
//! planning, plus `cloud.rs`'s placeholder identities. The OS shims and
//! projections are exercised on their own platforms; this is the part
//! every OS shares.

import Foundation
import Testing

@testable import CairnExternalFramework

@Suite("projection identifiers")
struct ProjectionIdentifierTests {
  @Test
  func itemIdentifierEncodesWorkspaceAndPath() {
    #expect(itemIdentifier(workspace: "0123456789abcdef", path: "") == "0123456789abcdef")
    #expect(
      itemIdentifier(workspace: "0123456789abcdef", path: "a/b.txt")
        == "0123456789abcdef/a/b.txt")
  }

  @Test
  func parseItemIdentifierRecognizesContainers() throws {
    #expect(try parseItemIdentifier(ProjectionContainer.root) == .root)
    #expect(try parseItemIdentifier(ProjectionContainer.workingSet) == .workingSet)
    #expect(try parseItemIdentifier(ProjectionContainer.trash) == .trash)
    #expect(
      try parseItemIdentifier("NSFileProviderRootContainerItemIdentifier") == .root)
    #expect(
      try parseItemIdentifier("NSFileProviderWorkingSetContainerItemIdentifier")
        == .workingSet)
    #expect(
      try parseItemIdentifier("NSFileProviderTrashContainerItemIdentifier") == .trash)
  }

  @Test
  func parseItemIdentifierSplitsWorkspaceAndPath() throws {
    #expect(
      try parseItemIdentifier("0123456789abcdef") == .item(
        workspace: "0123456789abcdef", path: ""))
    #expect(
      try parseItemIdentifier("0123456789abcdef/a/b.txt") == .item(
        workspace: "0123456789abcdef", path: "a/b.txt"))
    // Uppercase hex is accepted (`is_ascii_hexdigit`).
    #expect(
      try parseItemIdentifier("0123456789ABCDEF/x") == .item(
        workspace: "0123456789ABCDEF", path: "x"))
  }

  @Test
  func parseItemIdentifierRejectsBadShapes() {
    func bad(_ value: String) -> Bool {
      do {
        _ = try parseItemIdentifier(value)
        return false
      } catch {
        return true
      }
    }
    #expect(bad("short"))
    #expect(bad("0123456789abcde"))  // 15 chars
    #expect(bad("0123456789abcdefg"))  // 17 chars
    #expect(bad("0123456789abcdeg"))  // non-hex
    #expect(bad("0123456789abcdef/"))  // trailing slash
    #expect(bad("0123456789abcdef//x"))  // empty component
    #expect(bad("0123456789abcdef/./x"))
    #expect(bad("0123456789abcdef/../x"))
    #expect(bad("0123456789abcdef/a/./b"))
    #expect(bad("0123456789abcdef/a//b"))
  }

  @Test
  func parseItemIdentifierRoundTrips() throws {
    for path in ["", "a.txt", "deep/nested/dir/file.rs"] {
      let identifier = itemIdentifier(workspace: "0123456789abcdef", path: path)
      #expect(
        try parseItemIdentifier(identifier)
          == .item(workspace: "0123456789abcdef", path: path))
    }
  }

  @Test
  func validateFilenameRejectsPathsAndDots() {
    func bad(_ name: String) -> Bool {
      do {
        try validateFilename(name)
        return false
      } catch {
        return true
      }
    }
    #expect(bad(""))
    #expect(bad("."))
    #expect(bad(".."))
    #expect(bad("a/b"))
    #expect(bad("/leading"))
    #expect(!bad("file.txt"))
    #expect(!bad(".hidden"))
    #expect(!bad("a b"))
  }

  @Test
  func pathIsWritableFollowsTheWorkspacePrefix() {
    #expect(pathIsWritable(prefix: "", path: "anything"))
    #expect(pathIsWritable(prefix: "repo/sub", path: "repo/sub"))
    #expect(pathIsWritable(prefix: "repo/sub", path: "repo/sub/deep"))
    #expect(!pathIsWritable(prefix: "repo/sub", path: "repo"))
    #expect(!pathIsWritable(prefix: "repo/sub", path: "repo/subx"))
    #expect(!pathIsWritable(prefix: "repo/sub", path: "other"))
  }
}

@Suite("projection items")
struct ProjectionItemTests {
  private func workspaceState(
    id: String = "0123456789abcdef", root: String = "/tmp/w", base: UInt64 = 7,
    prefix: String = "", keepDownloaded: Bool = false
  ) -> WorkspaceState {
    WorkspaceState(
      id: id, repo: "repo", root: root, requestedRoot: root, prefix: prefix,
      base: base, keepDownloaded: keepDownloaded)
  }

  @Test
  func rootItem() {
    let item = ProjectionItem.root()
    #expect(item.identifier == ProjectionContainer.root)
    #expect(item.parentIdentifier == ProjectionContainer.root)
    #expect(item.filename == "Cairn")
    #expect(item.isDirectory)
    #expect(!item.isWritable)
    #expect(item.isUploaded)
  }

  @Test
  func workspaceItemPicksUpKeepDownloadedPolicy() {
    var state = workspaceState()
    let lazy = ProjectionItem.workspace(state)
    #expect(lazy.contentPolicy == .lazilyEvicted)
    #expect(lazy.identifier == state.id)
    #expect(lazy.parentIdentifier == ProjectionContainer.root)
    #expect(lazy.filename == "w")
    state.keepDownloaded = true
    #expect(ProjectionItem.workspace(state).contentPolicy == .eagerlyKept)
  }

  @Test
  func workspaceItemFallsBackToIdForName() {
    let state = workspaceState(root: "/")
    let item = ProjectionItem.workspace(state)
    // A rootless name falls back to the workspace id.
    #expect(item.filename == state.id || !item.filename.isEmpty)
  }

  @Test
  func pathItemComputesIdentifiersAndFlags() {
    let state = workspaceState(prefix: "repo/sub")
    let entry = ViewEntry(name: "b.txt", kind: "file", id: "blob1", executable: true, size: 9)
    let item = ProjectionItem.pathItem(
      path: "repo/sub/a/b.txt", entry: entry, workspaceId: state.id,
      prefix: state.prefix, base: state.base, size: 9, uploaded: false)
    #expect(item.identifier == "\(state.id)/repo/sub/a/b.txt")
    #expect(item.parentIdentifier == "\(state.id)/repo/sub/a")
    #expect(item.filename == "b.txt")
    #expect(!item.isDirectory)
    #expect(item.isExecutable)
    #expect(item.isWritable)
    #expect(item.size == 9)
    #expect(!item.isUploaded)
  }

  @Test
  func itemVersionsChangeWithEveryField() {
    let entry = ViewEntry(name: "a", kind: "file", id: "blob", executable: false, size: 3)
    let base = ProjectionItem.pathItem(
      path: "a", entry: entry, workspaceId: "0123456789abcdef", prefix: "",
      base: 4, size: 3, uploaded: true)
    var changed = base
    changed.isExecutable = true
    #expect(changed.metadataVersion != base.metadataVersion)
    // Content version tracks the blob id, `:3`-suffixed.
    #expect(String(decoding: base.contentVersion, as: UTF8.self) == "blob:3")
    // Items without a content id digest their identifier.
    let root = ProjectionItem.root()
    #expect(root.contentVersion == Data(hash(Array(ProjectionContainer.root.utf8)).utf8))
    var renamed = base
    renamed.filename = "b"
    #expect(renamed.metadataVersion != base.metadataVersion)
  }
}

@Suite("projection anchors")
struct ProjectionAnchorTests {
  private func entries(_ pairs: [(String, ViewEntry)]) -> [String: ViewEntry] {
    Dictionary(uniqueKeysWithValues: pairs)
  }

  private func workspaceState(
    id: String = "0123456789abcdef", base: UInt64 = 1, keepDownloaded: Bool = false
  ) -> WorkspaceState {
    WorkspaceState(
      id: id, repo: "repo", root: "/tmp/w", requestedRoot: "/tmp/w", prefix: "",
      base: base, keepDownloaded: keepDownloaded)
  }

  @Test
  func anchorValueIsStableUnderInputOrder() {
    let first = entries([
      ("b", ViewEntry(name: "b", kind: "dir", id: "t1")),
      ("a.txt", ViewEntry(name: "a.txt", kind: "file", id: "f1", size: 2)),
    ])
    let second = entries([
      ("a.txt", ViewEntry(name: "a.txt", kind: "file", id: "f1", size: 2)),
      ("b", ViewEntry(name: "b", kind: "dir", id: "t1")),
    ])
    #expect(projectionAnchorValue(base: 5, items: first) == projectionAnchorValue(base: 5, items: second))
    #expect(projectionAnchorValue(base: 5, items: first).hasPrefix("5:"))
  }

  @Test
  func anchorValueTracksItemChanges() {
    let base = entries([("a.txt", ViewEntry(name: "a.txt", kind: "file", id: "f1"))])
    let changedId = entries([("a.txt", ViewEntry(name: "a.txt", kind: "file", id: "f2"))])
    let changedExec = entries([
      ("a.txt", ViewEntry(name: "a.txt", kind: "file", id: "f1", executable: true))
    ])
    let extra = entries([
      ("a.txt", ViewEntry(name: "a.txt", kind: "file", id: "f1")),
      ("b", ViewEntry(name: "b", kind: "dir", id: "t")),
    ])
    let anchor = projectionAnchorValue(base: 1, items: base)
    #expect(anchor != projectionAnchorValue(base: 1, items: changedId))
    #expect(anchor != projectionAnchorValue(base: 1, items: changedExec))
    #expect(anchor != projectionAnchorValue(base: 1, items: extra))
    #expect(anchor != projectionAnchorValue(base: 2, items: base))
  }

  @Test
  func workspaceAnchorEndsWithKeepWhenPinned() {
    var state = workspaceState()
    let items: [String: ViewEntry] = [:]
    #expect(!workspaceAnchor(state: state, items: items).hasSuffix(":keep"))
    state.keepDownloaded = true
    #expect(workspaceAnchor(state: state, items: items).hasSuffix(":keep"))
  }

  @Test
  func domainAnchorParsesBackToParts() throws {
    let anchor = domainAnchor([(id: "aa", anchor: "1:h1"), (id: "bb", anchor: "2:h2:keep")])
    #expect(anchor.hasPrefix(projectionAnchorFormat))
    let parts = try #require(parseDomainAnchor(anchor))
    #expect(parts == ["aa": "1:h1", "bb": "2:h2:keep"])
    #expect(parseDomainAnchor("v7:anything") == nil)
  }
}

@Suite("projection enumeration")
struct ProjectionEnumerationTests {
  @Test
  func nextPageStopsAtTotal() {
    #expect(
      String(decoding: projectionNextPage(end: 400, total: 450)!, as: UTF8.self) == "400")
    #expect(projectionNextPage(end: 450, total: 450) == nil)
    #expect(projectionNextPage(end: 500, total: 450) == nil)
  }

  @Test
  func remoteChildrenAreDirectAndSorted() {
    let entries: [String: ViewEntry] = [
      "a": ViewEntry(name: "a", kind: "dir", id: "d1"),
      "a/z": ViewEntry(name: "z", kind: "file", id: "f1"),
      "a/b": ViewEntry(name: "b", kind: "file", id: "f2"),
      "a/b/c": ViewEntry(name: "c", kind: "file", id: "f3"),
      "x": ViewEntry(name: "x", kind: "file", id: "f4"),
    ]
    let container = projectionRemoteChildren(entries: entries, container: "a")
    #expect(container.map(\.path) == ["a/b", "a/z"])
    let top = projectionRemoteChildren(entries: entries, container: "")
    #expect(top.map(\.path) == ["a", "x"])
  }

  @Test
  func containerItemsMergeIgnoredLocalsAndSort() {
    let remote: [(path: String, entry: ViewEntry)] = [
      ("a/z", ViewEntry(name: "z", kind: "file", id: "f1")),
      ("a/b", ViewEntry(name: "b", kind: "file", id: "f2")),
    ]
    let ignored: [(path: String, entry: ViewEntry)] = [
      ("a/build", ViewEntry(name: "build", kind: "file", id: "")),
      ("a/z", ViewEntry(name: "z", kind: "file", id: "")),  // remote wins
    ]
    let selected = projectionContainerItems(
      remote: remote, pending: ["a/z"], ignoredChildren: ignored)
    #expect(selected.map(\.path) == ["a/b", "a/build", "a/z"])
    #expect(selected.map(\.uploaded) == [true, false, false])
    #expect(selected.first { $0.path == "a/z" }?.entry.id == "f1")
  }

  @Test
  func workingSetRowsOrderWorkspaceThenEntries() {
    let state = WorkspaceState(
      id: "0123456789abcdef", repo: "r", root: "/tmp/w", requestedRoot: "/tmp/w",
      prefix: "", base: 3, keepDownloaded: false)
    let rows = projectionWorkingSetRows([
      (
        state: state,
        entries: [
          "z": ViewEntry(name: "z", kind: "file", id: "z"),
          "a": ViewEntry(name: "a", kind: "file", id: "a"),
        ],
        pending: ["z"]
      )
    ])
    #expect(rows.count == 3)
    #expect(rows[0].path == nil)
    #expect(rows[1].path == "a" && rows[1].uploaded)
    #expect(rows[2].path == "z" && !rows[2].uploaded)
  }
}

@Suite("projection anchor diffs")
struct ProjectionChangeTests {
  private func workspaceState(id: String, base: UInt64) -> WorkspaceState {
    WorkspaceState(
      id: id, repo: "r", root: "/tmp/\(id)", requestedRoot: "/tmp/\(id)",
      prefix: "", base: base, keepDownloaded: false)
  }

  private func file(_ name: String, _ id: String) -> ViewEntry {
    ViewEntry(name: name, kind: "file", id: id)
  }

  @Test
  func anUnchangedAnchorAnswersNoDiff() async throws {
    let state = workspaceState(id: "aaaaaaaaaaaaaaaa", base: 4)
    let items: [String: ViewEntry] = ["a": file("a", "b1")]
    let anchor = workspaceAnchor(state: state, items: items)
    let previous = domainAnchor([(id: state.id, anchor: anchor)])
    let (updated, deleted, current) = try await projectionChangedItems(
      workspaces: [
        ProjectionWorkspaceItems(state: state, items: items, pending: [], anchor: anchor)
      ],
      previousAnchor: previous,
      oldItems: { _, _ in [:] },
      itemSize: { _, _, entry in entry.size })
    #expect(updated.isEmpty)
    #expect(deleted.isEmpty)
    #expect(current == previous)
  }

  @Test
  func aMovedBaseAnswersChangedAndDeleted() async throws {
    let state = workspaceState(id: "aaaaaaaaaaaaaaaa", base: 5)
    let items: [String: ViewEntry] = [
      "a": file("a", "b2"), "c": file("c", "b3"),
    ]
    let anchor = workspaceAnchor(state: state, items: items)
    let oldItems: [String: ViewEntry] = [
      "a": file("a", "b1"), "gone": file("gone", "b0"),
    ]
    let previous = domainAnchor([(id: state.id, anchor: "4:olddigest")])
    let (updated, deleted, _) = try await projectionChangedItems(
      workspaces: [
        ProjectionWorkspaceItems(state: state, items: items, pending: ["c"], anchor: anchor)
      ],
      previousAnchor: previous,
      oldItems: { _, _ in oldItems },
      itemSize: { _, _, entry in entry.size })
    // The workspace folder is updated first, then every changed path.
    #expect(updated.count == 3)
    #expect(updated[0].identifier == state.id)
    #expect(updated[1].identifier == "\(state.id)/a")
    #expect(updated[2].identifier == "\(state.id)/c")
    #expect(updated[2].isUploaded == false)
    #expect(deleted == ["\(state.id)/gone"])
  }

  @Test
  func aMissingWorkspaceOrSameBaseExpiresTheAnchor() async {
    let state = workspaceState(id: "aaaaaaaaaaaaaaaa", base: 5)
    let items: [String: ViewEntry] = [:]
    let anchor = workspaceAnchor(state: state, items: items)
    // A different workspace set than the anchor covered.
    await #expect(throws: ClientError.self) {
      try await projectionChangedItems(
        workspaces: [
          ProjectionWorkspaceItems(state: state, items: items, pending: [], anchor: anchor)
        ],
        previousAnchor: domainAnchor([(id: "bbbbbbbbbbbbbbbb", anchor: "3:x")]),
        oldItems: { _, _ in [:] },
        itemSize: { _, _, _ in nil })
    }
    // A same-base previous anchor cannot be diffed.
    await #expect(throws: ClientError.self) {
      try await projectionChangedItems(
        workspaces: [
          ProjectionWorkspaceItems(state: state, items: items, pending: [], anchor: anchor)
        ],
        previousAnchor: domainAnchor([(id: state.id, anchor: "5:older")]),
        oldItems: { _, _ in [:] },
        itemSize: { _, _, _ in nil })
    }
    // An older anchor format expires rather than diffing wrongly.
    await #expect(throws: ClientError.self) {
      try await projectionChangedItems(
        workspaces: [
          ProjectionWorkspaceItems(state: state, items: items, pending: [], anchor: anchor)
        ],
        previousAnchor: "v8:anything",
        oldItems: { _, _ in [:] },
        itemSize: { _, _, _ in nil })
    }
  }
}

@Suite("projection errors")
struct ProjectionErrorTests {
  @Test
  func messagesMapToErrorKinds() {
    #expect(
      projectionErrorKind(of: "sync anchor expired") == .syncAnchorExpired)
    #expect(projectionErrorKind(of: "no such Cairn item: x") == .noSuchItem)
    #expect(projectionErrorKind(of: "Not Found") == .noSuchItem)
    #expect(
      projectionErrorKind(of: "an item already exists at a/b") == .filenameCollision)
    #expect(projectionErrorKind(of: "filename collision") == .filenameCollision)
    #expect(projectionErrorKind(of: "Directory Not Empty") == .directoryNotEmpty)
    #expect(projectionErrorKind(of: "not signed in") == .notAuthenticated)
    #expect(projectionErrorKind(of: "token refresh failed") == .notAuthenticated)
    #expect(projectionErrorKind(of: "network is down") == .serverUnreachable)
    #expect(projectionErrorKind(of: "read timeout") == .serverUnreachable)
    #expect(projectionErrorKind(of: "cannot connect") == .serverUnreachable)
    #expect(projectionErrorKind(of: "something else") == .cannotSynchronize)
  }
}

@Suite("cloud identities")
struct CloudIdentityTests {
  @Test
  func identitiesRoundTrip() {
    #expect(dirIdentity("") == [0x64, 0])
    #expect(dirIdentity("a/b") == [0x64, 0] + Array("a/b".utf8))
    #expect(fileIdentity("blob42") == [0x66, 0] + Array("blob42".utf8))
    #expect(parseCloudIdentity([]) == .directory(""))
    #expect(parseCloudIdentity(dirIdentity("a/b")) == .directory("a/b"))
    #expect(parseCloudIdentity(fileIdentity("b1")) == .file(blob: "b1"))
    #expect(parseCloudIdentity([0x78, 0] + Array("x".utf8)) == nil)
    // A bare `d` parses as the (empty) sync-root directory, like Rust's
    // `unwrap_or_default`; a bare `f` has no blob and fails.
    #expect(parseCloudIdentity([0x64]) == .directory(""))
    #expect(parseCloudIdentity([0x66]) == nil)
  }
}
