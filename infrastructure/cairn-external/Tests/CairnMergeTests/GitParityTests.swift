import Foundation
import Testing

@testable import CairnMerge

/// Conflict markers against git's: each `git:` text is what
/// `git merge-file -p --diff3 -L "main (seq 7)" -L base -L "your change"
/// main base ours` printed for the same three files (git 2.x). A conflicted
/// workspace file must read exactly as git would have left it.
@Suite("conflict markers match git merge-file --diff3")
struct GitParityTests {
  private let labels = MergeLabels(main: "main (seq 7)", base: "base", ours: "your change")

  private func expectGitParity(base: String, main: String, ours: String, git: String) {
    let merged = threeWay(base: Data(base.utf8), main: Data(main.utf8), ours: Data(ours.utf8), labels: labels)
    guard case .conflict(let marked?) = merged else {
      Issue.record("expected a conflict, got \(merged)")
      return
    }
    #expect(String(decoding: marked, as: UTF8.self) == git)
  }

  @Test func oneLineBothChanged() {
    expectGitParity(
      base: "a\nb\nc\n",
      main: "a\nB-main\nc\n",
      ours: "a\nB-ours\nc\n",
      git: "a\n<<<<<<< main (seq 7)\nB-main\n||||||| base\nb\n=======\nB-ours\n>>>>>>> your change\nc\n")
  }

  @Test func twoSeparateHunks() {
    expectGitParity(
      base: "1\n2\n3\n4\n5\n6\n7\n8\n9\n",
      main: "1\nTWO-main\n3\n4\n5\n6\n7\nEIGHT-main\n9\n",
      ours: "1\nTWO-ours\n3\n4\n5\n6\n7\nEIGHT-ours\n9\n",
      git: "1\n<<<<<<< main (seq 7)\nTWO-main\n||||||| base\n2\n=======\nTWO-ours\n>>>>>>> your change\n3\n4\n5\n6\n7\n<<<<<<< main (seq 7)\nEIGHT-main\n||||||| base\n8\n=======\nEIGHT-ours\n>>>>>>> your change\n9\n")
  }

  @Test func multiLineHunk() {
    expectGitParity(
      base: "x\none\ntwo\nthree\ny\n",
      main: "x\nONE\nTWO\ny\n",
      ours: "x\nuno\ndos\ntres\ncuatro\ny\n",
      git: "x\n<<<<<<< main (seq 7)\nONE\nTWO\n||||||| base\none\ntwo\nthree\n=======\nuno\ndos\ntres\ncuatro\n>>>>>>> your change\ny\n")
  }

  @Test func deletedVersusEdited() {
    expectGitParity(
      base: "keep\ngo\nkeep2\n",
      main: "keep\nkeep2\n",
      ours: "keep\nGO-edited\nkeep2\n",
      git: "keep\n<<<<<<< main (seq 7)\n||||||| base\ngo\n=======\nGO-edited\n>>>>>>> your change\nkeep2\n")
  }

  @Test func bothAddedAtEnd() {
    expectGitParity(
      base: "start\n",
      main: "start\nmain tail\n",
      ours: "start\nour tail\n",
      git: "start\n<<<<<<< main (seq 7)\nmain tail\n||||||| base\n=======\nour tail\n>>>>>>> your change\n")
  }

  @Test func noTrailingNewline() {
    expectGitParity(
      base: "a\nb",
      main: "a\nmain",
      ours: "a\nours",
      git: "a\n<<<<<<< main (seq 7)\nmain\n||||||| base\nb\n=======\nours\n>>>>>>> your change\n")
  }
}
