import Foundation
import Testing

@testable import CairnMerge

@Suite("merge")
struct MergeTests {
  private func clean(_ result: Merge) -> String {
    switch result {
    case .clean(let bytes):
      return String(decoding: bytes, as: UTF8.self)
    case .conflict:
      Issue.record("expected a clean merge")
      return ""
    }
  }

  // MARK: - merge.rs tests

  @Test func testSeparateLinesMerge() {
    let base = Data("a\nb\nc\nd\ne\n".utf8)
    let main = Data("A\nb\nc\nd\ne\n".utf8)
    let ours = Data("a\nb\nc\nd\nE\n".utf8)
    #expect(
      clean(threeWay(base: base, main: main, ours: ours))
        == "A\nb\nc\nd\nE\n")
  }

  @Test func testSameLineConflicts() {
    let result = threeWay(
      base: Data("a\nb\n".utf8),
      main: Data("a\nmain\n".utf8),
      ours: Data("a\nours\n".utf8))
    guard case .conflict(let text?) = result else {
      Issue.record("expected a text conflict")
      return
    }
    let t = String(decoding: text, as: UTF8.self)
    #expect(
      t.contains("<<<<<<< main\nmain\n") && t.contains(">>>>>>> changeset"),
      "\(t)")
  }

  @Test func testBinaryConflictsWithoutText() {
    let result = threeWay(
      base: Data([0, 0x61]),
      main: Data([0, 0x62]),
      ours: Data([0, 0x63]))
    guard case .conflict(let text) = result, text == nil else {
      Issue.record("expected a binary conflict")
      return
    }
  }

  // MARK: - early-return paths

  @Test func testMainUnchangedTakesOurs() {
    let base = Data("a\nb\n".utf8)
    let main = Data("a\nb\n".utf8)
    let ours = Data("a\nc\n".utf8)
    #expect(clean(threeWay(base: base, main: main, ours: ours)) == "a\nc\n")
  }

  @Test func testOursEqualsMainTakesOurs() {
    let base = Data("a\nb\n".utf8)
    let side = Data("a\nc\n".utf8)
    // ours == main: the changeset already matches main.
    #expect(clean(threeWay(base: base, main: side, ours: side)) == "a\nc\n")
  }

  @Test func testOursUnchangedTakesMain() {
    let base = Data("a\nb\n".utf8)
    let main = Data("a\nc\n".utf8)
    let ours = Data("a\nb\n".utf8)
    #expect(clean(threeWay(base: base, main: main, ours: ours)) == "a\nc\n")
  }

  // MARK: - binary detection

  @Test func testIsBinaryChecksFirst8000Bytes() {
    #expect(isBinary(Data([0x61, 0x00, 0x62])))
    var atBoundary = Data(repeating: 0x61, count: 7999)
    atBoundary.append(0)
    #expect(isBinary(atBoundary))
    var pastBoundary = Data(repeating: 0x61, count: 8000)
    pastBoundary.append(0)
    #expect(!isBinary(pastBoundary))
    #expect(!isBinary(Data("hello\n".utf8)))
    #expect(!isBinary(Data()))
  }

  // MARK: - byte-level / non-UTF-8 handling

  @Test func testNonUtf8CleanMerge() {
    // Same shape as testSeparateLinesMerge but with non-UTF-8 line bytes;
    // merging is byte-level, so invalid UTF-8 is fine as long as there is
    // no NUL in the first 8000 bytes.
    let base = Data("a\nb\nc\nd\ne\n".utf8)
    var mainBytes = Data("a\nb\nc\nd\ne\n".utf8)
    mainBytes[0] = 0xFF
    var oursBytes = Data("a\nb\nc\nd\ne\n".utf8)
    oursBytes[8] = 0xFE
    guard case .clean(let bytes) = threeWay(base: base, main: mainBytes, ours: oursBytes)
    else {
      Issue.record("expected a clean merge")
      return
    }
    var expected = Data("a\nb\nc\nd\ne\n".utf8)
    expected[0] = 0xFF
    expected[8] = 0xFE
    #expect(bytes == expected)
  }

  @Test func testNonUtf8Conflict() {
    // Both sides rewrite overlapping lines: diffy renders a conflict, with
    // the raw (non-UTF-8) line bytes preserved inside it. This matches
    // diffy::MergeOptions::merge_bytes on the same input.
    let base = Data([0x61, 0x0A, 0x62, 0x0A])  // "a\nb\n"
    let main = Data([0x61, 0x0A, 0xFF, 0x0A])  // "a\n\xFF\n"
    let ours = Data([0x63, 0x0A, 0x62, 0x0A])  // "c\nb\n"
    guard case .conflict(let bytes?) = diff3Merge(base: base, main: main, ours: ours)
    else {
      Issue.record("expected a text conflict")
      return
    }
    var expected = Data("<<<<<<< main\n".utf8)
    expected.append(contentsOf: [0x61, 0x0A, 0xFF, 0x0A])
    expected.append(contentsOf: "||||||| base\na\nb\n=======\nc\nb\n>>>>>>> changeset\n".utf8)
    #expect(bytes == expected)
  }

  @Test func testEmptyBaseBothSidesInsert() {
    let result = threeWay(
      base: Data(),
      main: Data("a\n".utf8),
      ours: Data("b\n".utf8))
    guard case .conflict(let text?) = result else {
      Issue.record("expected a text conflict")
      return
    }
    #expect(
      String(decoding: text, as: UTF8.self)
        == "<<<<<<< main\na\n||||||| base\n=======\nb\n>>>>>>> changeset\n")
  }

  // MARK: - diffy merge tests (ported from diffy/src/merge/tests.rs)
  //
  // diffy calls the sides (ancestor, ours, theirs); through `threeWay` those
  // are (base, main, ours) and the markers are relabelled main/base/changeset.

  private enum Expected {
    case clean(String)
    case conflict(String)
  }

  private func assertMerge(
    _ base: String, _ main: String, _ ours: String, _ expected: Expected,
    _ message: String
  ) {
    let result = diff3Merge(
      base: Data(base.utf8), main: Data(main.utf8), ours: Data(ours.utf8))
    switch (expected, result) {
    case (.clean(let expected), .clean(let actual)):
      #expect(
        String(decoding: actual, as: UTF8.self) == expected,
        Comment(rawValue: message))
    case (.conflict(let expected), .conflict(let actual?)):
      #expect(
        String(decoding: actual, as: UTF8.self) == expected,
        Comment(rawValue: message))
    default:
      Issue.record("\(message)\nexpected=\(expected)\nactual=\(result)")
    }
  }

  @Test func testMerge() {
    let original = """
      carrots
      garlic
      onions
      salmon
      mushrooms
      tomatoes
      salt

      """
    let a = """
      carrots
      salmon
      mushrooms
      tomatoes
      garlic
      onions
      salt

      """
    let b = """
      carrots
      salmon
      garlic
      onions
      mushrooms
      tomatoes
      salt

      """

    assertMerge(original, original, original, .clean(original), "Equal case #1")
    assertMerge(original, a, a, .clean(a), "Equal case #2")
    assertMerge(original, b, b, .clean(b), "Equal case #3")

    var expected = """
      carrots
      <<<<<<< main
      salmon
      ||||||| base
      garlic
      onions
      salmon
      =======
      salmon
      garlic
      onions
      >>>>>>> changeset
      mushrooms
      tomatoes
      garlic
      onions
      salt

      """
    assertMerge(original, a, b, .conflict(expected), "Single Conflict case")

    expected = """
      carrots
      <<<<<<< main
      salmon
      garlic
      onions
      ||||||| base
      garlic
      onions
      salmon
      =======
      salmon
      >>>>>>> changeset
      mushrooms
      tomatoes
      garlic
      onions
      salt

      """
    assertMerge(original, b, a, .conflict(expected), "Reverse Single Conflict case")

    let original2 = """
      carrots
      garlic
      onions
      salmon
      tomatoes
      salt

      """
    let a2 = """
      carrots
      salmon
      tomatoes
      garlic
      onions
      salt

      """
    let b2 = """
      carrots
      salmon
      garlic
      onions
      tomatoes
      salt

      """
    expected = """
      carrots
      <<<<<<< main
      salmon
      tomatoes
      ||||||| base
      =======
      salmon
      >>>>>>> changeset
      garlic
      onions
      <<<<<<< main
      ||||||| base
      salmon
      tomatoes
      =======
      tomatoes
      >>>>>>> changeset
      salt

      """
    assertMerge(original2, a2, b2, .conflict(expected), "Multiple Conflict case")

    expected = """
      carrots
      <<<<<<< main
      salmon
      ||||||| base
      =======
      salmon
      tomatoes
      >>>>>>> changeset
      garlic
      onions
      <<<<<<< main
      tomatoes
      ||||||| base
      salmon
      tomatoes
      =======
      >>>>>>> changeset
      salt

      """
    assertMerge(original2, b2, a2, .conflict(expected), "Reverse Multiple Conflict case")
  }

  @Test func testMyersDiffyVsGit() {
    let original = """
      void Chunk_copy(Chunk *src, size_t src_start, Chunk *dst, size_t dst_start, size_t n)
      {
          if (!Chunk_bounds_check(src, src_start, n)) return;
          if (!Chunk_bounds_check(dst, dst_start, n)) return;

          memcpy(dst->data + dst_start, src->data + src_start, n);
      }

      int Chunk_bounds_check(Chunk *chunk, size_t start, size_t n)
      {
          if (chunk == NULL) return 0;

          return start <= chunk->length && n <= chunk->length - start;
      }

      """
    let a = """
      int Chunk_bounds_check(Chunk *chunk, size_t start, size_t n)
      {
          if (chunk == NULL) return 0;

          return start <= chunk->length && n <= chunk->length - start;
      }

      void Chunk_copy(Chunk *src, size_t src_start, Chunk *dst, size_t dst_start, size_t n)
      {
          if (!Chunk_bounds_check(src, src_start, n)) return;
          if (!Chunk_bounds_check(dst, dst_start, n)) return;

          memcpy(dst->data + dst_start, src->data + src_start, n);
      }

      """
    let b = """
      void Chunk_copy(Chunk *src, size_t src_start, Chunk *dst, size_t dst_start, size_t n)
      {
          if (!Chunk_bounds_check(src, src_start, n)) return;
          if (!Chunk_bounds_check(dst, dst_start, n)) return;

          // copy the bytes
          memcpy(dst->data + dst_start, src->data + src_start, n);
      }

      int Chunk_bounds_check(Chunk *chunk, size_t start, size_t n)
      {
          if (chunk == NULL) return 0;

          return start <= chunk->length && n <= chunk->length - start;
      }

      """

    let expectedDiffy = """
      int Chunk_bounds_check(Chunk *chunk, size_t start, size_t n)
      {
          if (chunk == NULL) return 0;

          return start <= chunk->length && n <= chunk->length - start;
      }

      void Chunk_copy(Chunk *src, size_t src_start, Chunk *dst, size_t dst_start, size_t n)
      {
          if (!Chunk_bounds_check(src, src_start, n)) return;
          if (!Chunk_bounds_check(dst, dst_start, n)) return;

          // copy the bytes
          memcpy(dst->data + dst_start, src->data + src_start, n);
      }

      """

    assertMerge(original, a, b, .clean(expectedDiffy), "Myers diffy merge")
  }

  @Test func testCorrectRangeIsUsedForBothCase() {
    let base = """

      class GithubCall(db.Model):

      `url`: URL of request Example.`https://api.github.com`

      """
    let theirs = """

      class GithubCall(db.Model):

      `repo`: String field. Github repository fields. Example: `amitu/python`

      """
    let ours = """

      class Call(models.Model):
      `body`: String field. The payload of the webhook call from the github.

      `repo`: String field. Github repository fields. Example: `amitu/python`

      """
    let expected = """

      class Call(models.Model):
      `body`: String field. The payload of the webhook call from the github.

      `repo`: String field. Github repository fields. Example: `amitu/python`

      """

    // diffy merge(base, ours, theirs): ours is `main` here, theirs is `ours`.
    assertMerge(base, ours, theirs, .clean(expected), "MergeRange::Both case")
  }

  @Test func testDeleteAndInsertConflict() {
    let base = """

      {
          int a = 2;
      }

      """
    let ours = """

      {
      }

      """
    let theirs = """

      {
          int a = 2;
          int b = 3;
      }

      """

    var expected = """

      {
      <<<<<<< main
      ||||||| base
          int a = 2;
      =======
          int a = 2;
          int b = 3;
      >>>>>>> changeset
      }

      """
    assertMerge(
      base, ours, theirs, .conflict(expected),
      "MergeRange (Ours::delete, Theirs::insert) conflict")

    expected = """

      {
      <<<<<<< main
          int a = 2;
          int b = 3;
      ||||||| base
          int a = 2;
      =======
      >>>>>>> changeset
      }

      """
    assertMerge(
      base, theirs, ours, .conflict(expected),
      "MergeRange (Theirs::delete, Ours::insert) conflict")
  }
}
