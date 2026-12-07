import KernelProfileCheck
import Testing

private func lines(_ source: String) -> [Int] {
  UnsafeInvariantChecker.diagnostics(source: source, file: "t.swift").map { $0.position!.line }
}

@Test func unsafeNeedsAnInvariantComment() {
  let diagnostics = UnsafeInvariantChecker.diagnostics(
    source: """
      func read(_ p: UnsafePointer<UInt8>) -> UInt8 {
        unsafe p.pointee
      }
      """, file: "t.swift")
  #expect(
    diagnostics.map(\.rendered) == [
      "t.swift:2:3: error: TARWIN-K0003: `unsafe` without a comment stating its invariant (`// Invariant: …`)"
    ])
}

@Test func commentOnTheLineTheStatementOrTheFunctionCovers() {
  #expect(
    lines(
      """
      func a(_ p: UnsafePointer<UInt8>) -> UInt8 {
        unsafe p.pointee  // Invariant: the caller pinned `p`.
      }
      func b(_ p: UnsafePointer<UInt8>) -> UInt8 {
        // Invariant: the caller pinned `p`.
        let value =
          unsafe p.pointee
        return value
      }
      /// Documentation.
      // Invariant: the caller pinned `p`,
      // for the whole call.
      @inline(__always)
      @discardableResult
      func c(_ p: UnsafePointer<UInt8>) -> UInt8 {
        if true {
          for _ in 0..<1 { return unsafe p.pointee }
        }
        return unsafe p[1]
      }
      /* Invariant: block comments count too. */
      func d(_ p: UnsafePointer<UInt8>) -> UInt8 { unsafe p.pointee }
      // Invariant: the caller pinned `p` for the whole call.
      @unsafe private borrowing func e(_ p: UnsafePointer<UInt8>)
        -> UInt8
      {
        return unsafe p.pointee
      }
      // Invariant: the caller pinned `p` for the whole constrained call.
      func f<T: BinaryInteger>(_ value: T, _ p: UnsafePointer<UInt8>)
        -> UInt8
        where T.Magnitude: UnsignedInteger
      {
        return unsafe p.pointee
      }
      // Invariant: the caller pinned `raw` for the whole conversion.
      private static func g(_ raw: UnsafeMutableRawPointer?) -> UnsafeMutablePointer<
        UInt8
      >? {
        guard let raw = unsafe raw else { return nil }
        return unsafe raw.assumingMemoryBound(to: UInt8.self)
      }
      """
    ).isEmpty)
}

@Test func commentMustBeAdjacentAndStateAnInvariant() {
  #expect(
    lines(
      """
      // Invariant: too far away.

      func a(_ p: UnsafePointer<UInt8>) -> UInt8 { unsafe p.pointee }
      // The pointer is fine, trust me.
      func b(_ p: UnsafePointer<UInt8>) -> UInt8 { unsafe p.pointee }
      func c(_ p: UnsafePointer<UInt8>) -> UInt8 {
        // Invariant: covers the first statement only.
        let first = unsafe p.pointee
        let second = unsafe p[1]
        return first &+ second
      }
      """) == [3, 5, 9])
}

@Test func aCommentOnATypeCoversNothing() {
  #expect(
    lines(
      """
      // Invariant: the buffer is pinned.
      struct Ring {
        let storage: UnsafeMutableBufferPointer<UInt8>
        var first: UInt8 { unsafe storage[0] }
        // Invariant: `index` is the caller's to check.
        subscript(index: Int) -> UInt8 {
          get { unsafe storage[index] }
          set { unsafe storage[index] = newValue }
        }
      }
      // Invariant: neither does one on an extension.
      extension Ring {
        func last() -> UInt8 { unsafe storage[storage.count - 1] }
        class func make() {}
      }
      """) == [4, 13])
}

@Test func onlyTheKeywordIsAnUnsafeExpression() {
  #expect(
    lines(
      """
      @unsafe struct Raw {}
      @unsafe func make() {}
      let text = "unsafe p.pointee \\(1) unsafe"
      let raw = #"unsafe "quoted" p"#
      let block = \"""
        unsafe p.pointee
        \"""
      // unsafe p.pointee
      /* unsafe p.pointee /* nested unsafe x */ unsafe y */
      func label(unsafe: Int) { label(unsafe: 1) }
      let unsafeValue = 1
      let member = Mode.unsafe
      enum Mode { case unsafe, safe }
      let `unsafe` = 2
      """
    ).isEmpty)
}

@Test func unsafeInsideAnInterpolationIsFound() {
  #expect(
    lines(
      """
      func show(_ p: UnsafePointer<UInt8>) -> String {
        "value \\(unsafe p.pointee) and \\("nested \\(unsafe p[1])")"
      }
      """) == [2, 2])
  #expect(
    lines(
      """
      // Invariant: the caller pinned `p`.
      func show(_ p: UnsafePointer<UInt8>) -> String { "value \\(unsafe p.pointee)" }
      """
    ).isEmpty)
}

@Test func forInAndBindingForms() {
  #expect(
    lines(
      """
      func sum(_ b: UnsafeBufferPointer<UInt8>, _ o: UnsafeRawPointer?) -> Int {
        var total = 0
        for unsafe byte in unsafe b { total += Int(byte) }
        guard let o = unsafe o else { return total }
        _ = o
        return total
      }
      """) == [3, 3, 4])
}
