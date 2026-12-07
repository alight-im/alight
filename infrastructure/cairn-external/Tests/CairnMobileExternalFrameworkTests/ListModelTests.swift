import CairnMobileExternalFramework
import Foundation
import Testing

@MainActor
@Suite("paged lists")
struct ListModelTests {
  @Test func requestsLoadOnePageAtATimeAndStopAtTheEnd() async {
    let remote = FakeRemote()
    let model = ChangesetListModel(remote: remote, repository: "tessera")
    let pageSize = ChangesetListModel.pageSize
    let total = await remote.changesetCount

    await model.changesets.reload()
    #expect(model.changesets.items.count == pageSize)
    #expect(await remote.count("changesets") == 1)

    var pages = 1
    while model.changesets.hasMore {
      await model.changesets.loadMore()
      pages += 1
    }
    #expect(model.changesets.items.map(\.id) == (1...UInt64(total)).map { $0 })
    #expect(await remote.count("changesets") == pages)
    // Past the end nothing more is read.
    await model.changesets.loadMore()
    #expect(await remote.count("changesets") == pages)
  }

  @Test func changingTheFilterStartsANewListFromItsFirstPage() async {
    let remote = FakeRemote()
    let model = ChangesetListModel(remote: remote, repository: "tessera")
    await model.changesets.reload()
    await model.changesets.loadMore()

    await model.show(.landed)
    #expect(model.filter == .landed)
    #expect(model.changesets.items.count == ChangesetListModel.pageSize)
    #expect(await remote.count("changesets landed") == 1)
  }

  @Test func onlyTheLastRowsLoadTheNextPage() async {
    let remote = FakeRemote()
    let model = HistoryModel(remote: remote, repository: "tessera")
    await model.entries.reload()
    let first = model.entries.items[0]
    await model.entries.loadMoreIfNeeded(after: first)
    #expect(await remote.count("history") == 1)
    if let last = model.entries.items.last {
      await model.entries.loadMoreIfNeeded(after: last)
    }
    #expect(await remote.count("history") == 2)
    #expect(model.entries.items.count == 2 * HistoryModel.pageSize)
    // Newest first, without gaps or repeats across the page boundary.
    let sequences = model.entries.items.map(\.sequence)
    #expect(sequences == sequences.sorted(by: >))
    #expect(Set(sequences).count == sequences.count)
  }

  @Test func laterFolderPagesStayOnTheSnapshotTheFirstPageWasReadAt() async {
    let remote = FakeRemote()
    let model = FolderModel(remote: remote, repository: "tessera", path: "", at: nil)
    await model.entries.reload()
    let pinned = model.sequence
    #expect(pinned == 230)
    await remote.set(main: 231)
    await model.entries.loadMore()
    #expect(await remote.folderSequences == [nil, 230])
    #expect(model.entries.items.count == 2 * FolderModel.pageSize)
  }

  @Test func aFolderAtASequenceReadsEveryPageThere() async {
    let remote = FakeRemote()
    let model = FolderModel(remote: remote, repository: "tessera", path: "src", at: 17)
    await model.entries.reload()
    await model.entries.loadMore()
    #expect(await remote.folderSequences == [17, 17])
  }

  @Test func aFileReadsItsLinesInPagesFromTheFirst() async {
    let remote = FakeRemote()
    let model = FileModel(remote: remote, repository: "tessera", path: "a.txt", at: nil)
    await model.reload()
    #expect(model.lines.count == FileModel.pageSize)
    while model.hasMore { await model.loadMore() }
    #expect(model.lines.count == model.totalLines)
    #expect(model.lines.last == "line \(model.totalLines ?? 0)")
  }

  @Test func aLandedChangePagesItsFilesAndKeepsItsEntry() async {
    let remote = FakeRemote()
    let model = LandedChangeModel(remote: remote, repository: "tessera", sequence: 9)
    await model.files.reload()
    while model.files.hasMore { await model.files.loadMore() }
    #expect(model.entry?.sequence == 9)
    #expect(model.files.items.map(\.path) == (0..<5).map { "dir/f\($0)" })
  }
}
