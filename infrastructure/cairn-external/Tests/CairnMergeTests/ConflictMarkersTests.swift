import Foundation
import Testing

@testable import CairnMerge

/// Reading conflict markers back: whether a file is still conflicted, and
/// what each hunk was resolved to, replayed on the same hunk later.
@Suite("conflict markers")
struct ConflictMarkersTests {
  private let labels = MergeLabels(main: "main (seq 3)", base: "base", ours: "your change")

  private func marked(_ base: String, _ main: String, _ ours: String) throws -> Data {
    guard case .conflict(let text?) = threeWay(
      base: Data(base.utf8), main: Data(main.utf8), ours: Data(ours.utf8), labels: labels)
    else {
      throw CancellationError()
    }
    return text
  }

  @Test func aMergedConflictHasMarkersAndItsResolutionHasNone() throws {
    let text = try marked("a\nb\nc\n", "a\nB1\nc\n", "a\nB2\nc\n")
    #expect(hasConflictMarkers(text))
    #expect(!hasConflictMarkers(Data("a\nB1 and B2\nc\n".utf8)))
  }

  @Test func aMarkdownUnderlineIsNotAMarker() {
    #expect(!hasConflictMarkers(Data("Title\n=======\n\ntext\n".utf8)))
  }

  @Test func eachHunkReadsBackWithItsThreeSections() throws {
    let text = try marked("1\n2\n3\n4\n5\n6\n7\n", "1\nM2\n3\n4\n5\n6\nM7\n", "1\nO2\n3\n4\n5\n6\nO7\n")
    let parsed = try #require(MarkedText(text))
    #expect(parsed.hunks.map { String(decoding: $0.main, as: UTF8.self) } == ["M2\n", "M7\n"])
    #expect(parsed.hunks.map { $0.base.map { String(decoding: $0, as: UTF8.self) } } == ["2\n", "7\n"])
    #expect(parsed.hunks.map { String(decoding: $0.ours, as: UTF8.self) } == ["O2\n", "O7\n"])
  }

  @Test func aResolutionReplaysOnTheSameHunksAndLeavesOthersMarked() throws {
    let text = try marked("1\n2\n3\n4\n5\n6\n7\n", "1\nM2\n3\n4\n5\n6\nM7\n", "1\nO2\n3\n4\n5\n6\nO7\n")
    let parsed = try #require(MarkedText(text))
    let resolved = Data("1\nM2+O2\n3\n4\n5\n6\nM7+O7\n".utf8)
    let chosen = try #require(parsed.resolutions(in: resolved))
    var remembered: [String: Data] = [:]
    for (hunk, resolution) in zip(parsed.hunks, chosen) { remembered[hunk.key] = resolution }

    let replayed = parsed.replaying(labels: labels) { remembered[$0.key] }
    #expect(replayed.remaining == 0)
    #expect(replayed.text == resolved)

    // Only the first hunk known: the second keeps its markers.
    let partly = parsed.replaying(labels: labels) { hunk in
      hunk.key == parsed.hunks[0].key ? remembered[hunk.key] : nil
    }
    #expect(partly.remaining == 1)
    #expect(MarkedText(partly.text)?.hunks == [parsed.hunks[1]])
  }

  @Test func aFileEditedOutsideItsHunksTeachesNothing() throws {
    let text = try marked("a\nb\nc\n", "a\nB1\nc\n", "a\nB2\nc\n")
    let parsed = try #require(MarkedText(text))
    #expect(parsed.resolutions(in: Data("z\nB\nc\n".utf8)) == nil)
  }
}
