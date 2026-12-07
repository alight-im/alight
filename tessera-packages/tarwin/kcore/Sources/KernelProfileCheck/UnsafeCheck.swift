// Tarwin section 8.1 rule 1 (`TARWIN-K0003`): every `unsafe` expression
// carries a comment stating the invariant that makes it sound.
//
// The comment is one containing `Invariant:`. It covers an `unsafe`
// expression when it is on the expression's line, on the first line of its
// statement, directly above that statement, or directly above a block the
// statement is in, up to and including the enclosing function, initializer,
// subscript or property. A comment above a type covers nothing: an
// invariant is stated where the code relying on it is.

public enum UnsafeInvariantChecker {
  public static let marker = "Invariant:"

  struct SourceLine {
    /// The line with comments and string contents blanked.
    var code: [UInt8] = []
    var comment: [UInt8] = []

    var isBlank: Bool { !code.contains { $0 != 0x20 && $0 != 0x09 } }
  }

  /// Split a file into code and comment text per line.
  static func lines(of text: String) -> [SourceLine] {
    let bytes = Array(text.utf8)
    var result: [SourceLine] = [SourceLine()]
    enum Mode {
      case code
      case lineComment
      case blockComment(depth: Int)
      case string(hashes: Int, multiline: Bool)
    }
    // Code inside a string interpolation returns to its string at the
    // matching parenthesis.
    var stack: [(mode: Mode, parens: Int)] = []
    var mode = Mode.code
    var parens = 0
    var index = 0

    func at(_ offset: Int) -> UInt8 { index + offset < bytes.count ? bytes[index + offset] : 0 }

    while index < bytes.count {
      let byte = bytes[index]
      if byte == 0x0A {
        if case .lineComment = mode { mode = .code }
        if case .string(_, false) = mode { mode = .code }
        result.append(SourceLine())
        index += 1
        continue
      }
      let last = result.count - 1
      switch mode {
      case .code:
        if byte == 0x2F, at(1) == 0x2F {
          mode = .lineComment
          result[last].code.append(0x20)
        } else if byte == 0x2F, at(1) == 0x2A {
          mode = .blockComment(depth: 1)
          result[last].code += [0x20, 0x20]
          index += 1
        } else if byte == 0x22 || (byte == 0x23 && (at(1) == 0x22 || at(1) == 0x23)) {
          var hashes = 0
          var cursor = index
          while cursor < bytes.count, bytes[cursor] == 0x23 {
            hashes += 1
            cursor += 1
          }
          if cursor < bytes.count, bytes[cursor] == 0x22 {
            let multiline =
              cursor + 2 < bytes.count && bytes[cursor + 1] == 0x22 && bytes[cursor + 2] == 0x22
            let length = cursor - index + (multiline ? 3 : 1)
            result[last].code += [UInt8](repeating: 0x22, count: length)
            index += length - 1
            mode = .string(hashes: hashes, multiline: multiline)
          } else {
            result[last].code.append(byte)
          }
        } else {
          if byte == 0x28 {
            parens += 1
          } else if byte == 0x29 {
            parens -= 1
            if parens < 0, let outer = stack.popLast() {
              mode = outer.mode
              parens = outer.parens
              result[last].code.append(0x20)
              index += 1
              continue
            }
          }
          result[last].code.append(byte)
        }
      case .lineComment:
        result[last].comment.append(byte)
        result[last].code.append(0x20)
      case .blockComment(let depth):
        if byte == 0x2A, at(1) == 0x2F {
          mode = depth == 1 ? .code : .blockComment(depth: depth - 1)
          result[last].code += [0x20, 0x20]
          index += 1
        } else if byte == 0x2F, at(1) == 0x2A {
          mode = .blockComment(depth: depth + 1)
          result[last].code += [0x20, 0x20]
          index += 1
        } else {
          result[last].comment.append(byte)
          result[last].code.append(0x20)
        }
      case .string(let hashes, let multiline):
        func hashesFollow(_ from: Int) -> Bool {
          var count = 0
          while count < hashes {
            if at(from + count) != 0x23 { return false }
            count += 1
          }
          return true
        }
        if byte == 0x5C, hashesFollow(1) {
          if at(1 + hashes) == 0x28 {
            stack.append((mode, parens))
            mode = .code
            parens = 0
            result[last].code += [UInt8](repeating: 0x20, count: hashes + 2)
            index += hashes + 1
          } else {
            // An escaped character, which may be a quote.
            result[last].code += [0x20, 0x20]
            index += hashes + 1
          }
        } else if byte == 0x22, !multiline || (at(1) == 0x22 && at(2) == 0x22),
          hashesFollow(multiline ? 3 : 1)
        {
          let length = (multiline ? 3 : 1) + hashes
          result[last].code += [UInt8](repeating: 0x22, count: length)
          index += length - 1
          mode = .code
        } else {
          result[last].code.append(0x20)
        }
      }
      index += 1
    }
    return result
  }

  private static func word(_ code: [UInt8], at index: Int) -> (text: String, end: Int) {
    var end = index
    while end < code.count, isIdentifierByte(code[end]) { end += 1 }
    return (String(decoding: code[index..<end], as: UTF8.self), end)
  }

  private static func hasMarker(_ line: SourceLine) -> Bool {
    String(decoding: line.comment, as: UTF8.self).contains(marker)
  }

  /// A comment block ending on the line above `line` (attribute lines in
  /// between belong to the declaration) holds the marker.
  private static func markerAbove(_ line: Int, in lines: [SourceLine]) -> Bool {
    var index = line - 1
    while index >= 0 {
      let code = lines[index].code.drop { $0 == 0x20 || $0 == 0x09 }
      if code.isEmpty {
        if lines[index].comment.isEmpty { return false }
        if hasMarker(lines[index]) { return true }
      } else if code.first == 0x40 {
        if hasMarker(lines[index]) { return true }
      } else {
        return false
      }
      index -= 1
    }
    return false
  }

  public static func diagnostics(source text: String, file: String) -> [KernelDiagnostic] {
    let lines = lines(of: text)
    var result: [KernelDiagnostic] = []
    // Open blocks: the first line of the statement each belongs to, and
    // whether it is a type's body.
    var blocks: [(header: Int, isType: Bool, parens: Int)] = []
    var parens = 0
    var statementStart = 0
    var statementWords: [String] = []
    var fresh = true
    var previousEndsOpen = false

    for (number, line) in lines.enumerated() {
      let code = line.code
      guard let first = code.firstIndex(where: { $0 != 0x20 && $0 != 0x09 }) else { continue }
      let lead = code[first]
      // `.member`, `?`, `:` and binary operators continue the statement
      // above; so do an opening brace of a multiline declaration or control
      // statement, a trailing effect/where-clause line, and a line after one
      // ending in an operator or comma.
      let firstWordEnd = isIdentifierByte(lead) ? word(code, at: first).end : first
      let firstWord = String(decoding: code[first..<firstWordEnd], as: UTF8.self)
      let continues =
        parens > 0 || previousEndsOpen
        || [0x2E, 0x3F, 0x3A, 0x26, 0x7C, 0x3D, 0x2B, 0x2A, 0x25, 0x3E, 0x3C, 0x7B]
          .contains(lead)
        || (lead == 0x2D && first + 1 < code.count && code[first + 1] == 0x3E)
        || ["where", "async", "throws", "rethrows"].contains(firstWord)
      if fresh || !continues {
        statementStart = number
        statementWords = []
      }
      fresh = false

      var index = first
      var previous: UInt8 = 0x20
      var lastWord = ""
      while index < code.count {
        let byte = code[index]
        if byte == 0x20 || byte == 0x09 {
          index += 1
          continue
        }
        if isIdentifierByte(byte) {
          let (text, end) = word(code, at: index)
          if text == "unsafe", previous != 0x40, previous != 0x2E, previous != 0x60,
            previous != 0x23, !["func", "var", "let", "case", "import"].contains(lastWord)
          {
            var next = end
            while next < code.count, code[next] == 0x20 || code[next] == 0x09 { next += 1 }
            let follower: UInt8 = next < code.count ? code[next] : 0x0A
            // `unsafe:` is a label, `unsafe =`, `unsafe,` and `unsafe)` a
            // variable; an expression follows the keyword otherwise.
            let isExpression =
              ![0x3A, 0x2C, 0x29, 0x5D, 0x7D, 0x2E, 0x3D].contains(follower)
              || (follower == 0x2E && next > end)
            if isExpression {
              var covered =
                hasMarker(line) || hasMarker(lines[statementStart])
                || markerAbove(statementStart, in: lines)
              var level = blocks.count - 1
              while !covered, level >= 0, !blocks[level].isType {
                covered =
                  hasMarker(lines[blocks[level].header])
                  || markerAbove(blocks[level].header, in: lines)
                level -= 1
              }
              if !covered {
                result.append(
                  KernelDiagnostic(
                    code: "TARWIN-K0003",
                    position: SourcePosition(file: file, line: number + 1, column: index + 1),
                    message: "`unsafe` without a comment stating its invariant (`// Invariant: …`)"
                  ))
              }
            }
          }
          statementWords.append(text)
          lastWord = text
          previous = code[end - 1]
          index = end
          continue
        }
        switch byte {
        case 0x28, 0x5B:
          parens += 1
        case 0x29, 0x5D:
          parens = max(0, parens - 1)
        case 0x7B:
          let member = statementWords.contains {
            ["func", "init", "deinit", "subscript", "var", "let"].contains($0)
          }
          let type = statementWords.contains {
            ["struct", "class", "enum", "extension", "protocol", "actor"].contains($0)
          }
          blocks.append((statementStart, type && !member, parens))
          parens = 0
          fresh = true
        case 0x7D:
          if let block = blocks.popLast() { parens = block.parens }
          fresh = true
        case 0x3B:
          fresh = true
        default:
          break
        }
        if fresh, byte == 0x7B || byte == 0x7D || byte == 0x3B {
          // What follows on this line starts a new statement here.
          statementStart = number
          statementWords = []
          // A closing brace may still be followed by `.member` below.
        }
        lastWord = ""
        previous = byte
        index += 1
      }
      fresh = false
      let tail = code.last { $0 != 0x20 && $0 != 0x09 } ?? 0x20
      previousEndsOpen =
        [0x2C, 0x3D, 0x2B, 0x2A, 0x2F, 0x25, 0x26, 0x7C, 0x3F, 0x2E, 0x2D, 0x3C, 0x3E]
          .contains(tail)
        || ["return", "try", "throw", "unsafe", "await"].contains(lastWord)
    }
    return result
  }
}
