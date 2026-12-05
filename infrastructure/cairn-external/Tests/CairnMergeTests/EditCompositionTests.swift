import Foundation
import Testing

@testable import CairnMerge

/// `threeWay`'s second pass: edits that diff3 calls conflicting although
/// they never change the same line.
@Suite("edit composition")
struct EditCompositionTests {
  private func merged(_ base: String, _ main: String, _ ours: String) -> String? {
    switch threeWay(base: Data(base.utf8), main: Data(main.utf8), ours: Data(ours.utf8)) {
    case .clean(let bytes): return String(decoding: bytes, as: UTF8.self)
    case .conflict: return nil
    }
  }

  @Test func testAdjacentLineEditsCompose() {
    #expect(merged("a\nb\nc\nd\n", "a\nB\nc\nd\n", "a\nb\nC\nd\n") == "a\nB\nC\nd\n")
  }

  @Test func testNonUtf8AdjacentEditsCompose() {
    let result = threeWay(
      base: Data([0x61, 0x0A, 0x62, 0x0A]),
      main: Data([0x61, 0x0A, 0xFF, 0x0A]),
      ours: Data([0x63, 0x0A, 0x62, 0x0A]))
    #expect(result == .clean(Data([0x63, 0x0A, 0xFF, 0x0A])))
  }

  @Test func testInsertionNextToReplacementComposes() {
    // Main changes line b; ours inserts right after it.
    #expect(merged("a\nb\nc\n", "a\nB\nc\n", "a\nb\nnew\nc\n") == "a\nB\nnew\nc\n")
  }

  @Test func testSameLineStillConflicts() {
    #expect(merged("a\nb\nc\n", "a\nmain\nc\n", "a\nours\nc\n") == nil)
  }

  @Test func testInsertionInsideReplacementConflicts() {
    #expect(merged("a\nb\nc\nd\n", "a\nX\nd\n", "a\nb\nnew\nc\nd\n") == nil)
  }

  @Test func testDifferentInsertionsAtOnePlaceConflict() {
    #expect(merged("a\nz\n", "a\nmain\nz\n", "a\nours\nz\n") == nil)
  }

  @Test func testImportsAddedOnBothSidesAreKept() {
    let base = "import Foundation\n\nlet x = 1\n"
    let main = "import Foundation\nimport HarmonyUI\n\nlet x = 1\n"
    let ours = "import Foundation\nimport SwiftUI\n\nlet x = 2\n"
    #expect(
      merged(base, main, ours)
        == "import Foundation\nimport HarmonyUI\nimport SwiftUI\n\nlet x = 2\n")
  }

  @Test func testSameImportAddedOnBothSidesOnce() {
    let base = "import Foundation\n\nlet x = 1\n"
    let main = "import Foundation\nimport HarmonyUI\n\nlet x = 1\n"
    let ours = "import Foundation\nimport HarmonyUI\nimport Kten\n\nlet x = 1\n"
    #expect(
      merged(base, main, ours)
        == "import Foundation\nimport HarmonyUI\nimport Kten\n\nlet x = 1\n")
  }

  @Test func testOneInsertionExtendingTheOtherTakesTheLonger() {
    #expect(merged("a\nz\n", "a\nb\nz\n", "a\nb\nc\nz\n") == "a\nb\nc\nz\n")
  }

  @Test func testUnterminatedLastLineIsNeverJoined() {
    // Main appends after an unterminated last line; ours changes line a.
    // Gluing would join lines, so it is left a conflict or merged right.
    let result = merged("a\nb", "a\nb\nc", "A\nb")
    #expect(result == nil || result == "A\nb\nc")
  }

  @Test func testPatienceAlignmentSettlesRepeatedLines() {
    // Blank lines and braces mislead a Myers alignment; unique lines anchor
    // the patience one.
    let base = """
      func a() {
      }

      func b() {
      }

      """
    let main = """
      func a() {
        one()
      }

      func b() {
      }

      """
    let ours = """
      func a() {
      }

      func b() {
        two()
      }

      """
    #expect(
      merged(base, main, ours) == """
        func a() {
          one()
        }

        func b() {
          two()
        }

        """)
  }

  @Test func testEditsComposeIntoAnyOrderOfSides() {
    let base = "1\n2\n3\n4\n5\n"
    let main = "1\nTWO\n3\n4\n5\n"
    let ours = "1\n2\nTHREE\n4\nFIVE\n"
    #expect(merged(base, main, ours) == "1\nTWO\nTHREE\n4\nFIVE\n")
    #expect(merged(base, ours, main) == "1\nTWO\nTHREE\n4\nFIVE\n")
  }

  @Test func testSameLineMergesWordByWordWhenEditsAreApart() {
    let base = "a\n  static let width = 0.98\nz\n"
    let main = "a\n  public static let width = 0.98\nz\n"
    let ours = "a\n  static let width = 0.96\nz\n"
    #expect(merged(base, main, ours) == "a\n  public static let width = 0.96\nz\n")
  }

  @Test func testSameWordChangedOnBothSidesConflicts() {
    #expect(merged("let x = 1\n", "let x = 2\n", "let x = 3\n") == nil)
  }

  @Test func testNeighbouringWordEditsConflict() {
    // `width` renamed on one side, its value changed on the other: they
    // meet across one space only, so this is left to a person.
    #expect(merged("width 1\n", "height 1\n", "width 2\n") == nil)
  }
}
