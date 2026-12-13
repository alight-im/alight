@testable import CairnExternalFramework
import Testing

@Suite("Directory entry versions")
struct DirectoryEntriesVersionTests {
  private let entries = [
    DirectoryEntryIdentity(name: "Sources", inode: 41),
    DirectoryEntryIdentity(name: "main.swift", inode: 42),
  ]

  @Test func theSameListingKeepsItsUsableVersion() {
    let version = directoryEntriesVersion(entries)

    #expect(version == directoryEntriesVersion(entries) && version != 0)
  }

  @Test func anAddedEntryChangesTheVersion() {
    #expect(
      directoryEntriesVersion(entries + [DirectoryEntryIdentity(name: "Tests", inode: 43)])
        != directoryEntriesVersion(entries))
  }

  @Test func aRenamedEntryChangesTheVersion() {
    var renamed = entries
    renamed[1].name = "renamed.swift"

    #expect(directoryEntriesVersion(renamed) != directoryEntriesVersion(entries))
  }

  @Test func aReplacedEntryChangesTheVersion() {
    var replaced = entries
    replaced[1].inode = 43

    #expect(directoryEntriesVersion(replaced) != directoryEntriesVersion(entries))
  }

  /// Names are length-prefixed: one list cannot impersonate another by
  /// moving a boundary between two entry names.
  @Test func nameBoundariesArePartOfTheVersion() {
    let split = [
      DirectoryEntryIdentity(name: "ab", inode: 41),
      DirectoryEntryIdentity(name: "c", inode: 42),
    ]
    let shifted = [
      DirectoryEntryIdentity(name: "a", inode: 41),
      DirectoryEntryIdentity(name: "bc", inode: 42),
    ]

    #expect(directoryEntriesVersion(split) != directoryEntriesVersion(shifted))
  }
}
