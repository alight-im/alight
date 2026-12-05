import Foundation

/// A dictionary while a klist document is being written.
final class KlistOutputDictionary {
  var entries: [String: KlistOutputNode] = [:]
}

/// An array while a klist document is being written.
final class KlistOutputArray {
  var elements: [KlistOutputNode] = []
}

/// Where a `superEncoder` puts its value once encoding finishes.
final class KlistEncodingContext {
  var node: KlistOutputNode?
}

/// One value in a klist being written. Number spellings are already canonical
/// decimal spellings in the document grammar.
indirect enum KlistOutputNode {
  case dictionary(KlistOutputDictionary)
  case array(KlistOutputArray)
  case string(String)
  case number(String)
  case bool(Bool)
  case date(Date)
  case data(Data)
  case reference(KlistEncodingContext)
}

extension Klist {
  /// The canonical klist document for a property-list-shaped dictionary.
  ///
  /// Dictionaries are written in sorted key order so packaging inputs are
  /// reproducible byte for byte. Values may be strings, booleans, numbers,
  /// dates, data, arrays and dictionaries, the same shapes ``dictionary(data:source:)``
  /// returns. Numbers must be finite and dates must land on a whole second:
  /// neither JSON-style exponents, nonfinite numbers nor fractional seconds
  /// are representable in the klist grammar.
  ///
  /// - Throws: ``KlistError`` when a value has no klist representation.
  public static func data(from dictionary: [String: Any]) throws -> Data {
    let root = try KlistOutputWriter.valueNode(dictionary, path: "<root>")
    return try KlistOutputWriter.document(root: root)
  }

  /// Atomically writes the canonical klist document for `dictionary` at `url`.
  ///
  /// Atomic replacement keeps a crash or an interrupted package build from
  /// leaving half a settings document behind for a later tool to parse.
  ///
  /// - Throws: ``KlistError`` when a value has no klist representation, or a
  ///   file-system error from the write.
  public static func write(_ dictionary: [String: Any], to url: URL) throws {
    try data(from: dictionary).write(to: url, options: .atomic)
  }
}

/// Canonical decimal spellings and conversion of Foundation's number types.
enum KlistNumber {
  /// The document spelling of a finite floating-point value.
  static func real(_ value: Double) throws -> String {
    guard value.isFinite else {
      throw KlistError("a klist number cannot hold \(value)")
    }
    return try canonical(value.description)
  }

  /// The document spelling of a decimal value.
  static func decimal(_ value: Decimal) throws -> String {
    try canonical(NSDecimalNumber(decimal: value).stringValue)
  }

  /// Whether `number` is one of Foundation's boolean objects rather than a
  /// numeric one. Boolean and integer objects are distinguishable by class on
  /// Darwin; where a corelibs implementation uses one class for both, the
  /// numeric interpretation remains the only portable one.
  static func boolean(_ number: NSNumber) -> Bool? {
    let booleanType = type(of: NSNumber(value: true))
    let integerType = type(of: NSNumber(value: Int8(1)))
    guard booleanType != integerType, type(of: number) == booleanType else { return nil }
    return number.boolValue
  }

  /// The document spelling of a property-list-shaped `NSNumber`.
  static func number(_ number: NSNumber) throws -> String {
    if let decimal = number as? NSDecimalNumber {
      return try canonical(decimal.stringValue)
    }

    let type = String(cString: number.objCType)
    switch type.first {
    case "c", "s", "i", "l", "q":
      return String(number.int64Value)
    case "C", "S", "I", "L", "Q":
      return String(number.uint64Value)
    case "f", "d":
      return try real(number.doubleValue)
    default:
      return try canonical(number.stringValue)
    }
  }

  /// Rewrites a decimal or exponent spelling as positional decimal in the
  /// klist grammar. Swift's floating-point descriptions use exponent notation
  /// for very large and small magnitudes; expanding the exponent keeps their
  /// shortest round-tripping digits while satisfying the format.
  static func canonical(_ spelling: String) throws -> String {
    var text = spelling
    guard !text.isEmpty, text.allSatisfy({ $0.isASCII }) else {
      throw KlistError("a klist number cannot hold `\(spelling)`")
    }

    var negative = false
    if text.first == "+" || text.first == "-" {
      negative = text.first == "-"
      text.removeFirst()
    }

    var exponent = 0
    var mantissa = text
    if let exponentIndex = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
      mantissa = String(text[..<exponentIndex])
      let exponentText = String(text[text.index(after: exponentIndex)...])
      guard let parsed = Int(exponentText), parsed > -10_000, parsed < 10_000 else {
        throw KlistError("a klist number cannot hold exponent `\(exponentText)`")
      }
      exponent = parsed
    }

    let pieces = mantissa.split(separator: ".", omittingEmptySubsequences: false)
    guard pieces.count <= 2 else {
      throw KlistError("a klist number cannot hold `\(spelling)`")
    }
    let integerDigits = String(pieces.first ?? "")
    let fractionDigits = pieces.count == 2 ? String(pieces[1]) : ""
    guard integerDigits.allSatisfy(\.isNumberASCII), fractionDigits.allSatisfy(\.isNumberASCII),
          !integerDigits.isEmpty || !fractionDigits.isEmpty
    else {
      throw KlistError("a klist number cannot hold `\(spelling)`")
    }

    let digits = integerDigits + fractionDigits
    let position = integerDigits.count + exponent
    let positional: String
    if position <= 0 {
      positional = "0." + String(repeating: "0", count: -position) + digits
    } else if position >= digits.count {
      positional = digits + String(repeating: "0", count: position - digits.count)
    } else {
      let point = digits.index(digits.startIndex, offsetBy: position)
      positional = String(digits[..<point]) + "." + String(digits[point...])
    }

    let split = positional.split(separator: ".", omittingEmptySubsequences: false)
    var integerPart = String(split.first ?? "0")
    while integerPart.count > 1, integerPart.first == "0" { integerPart.removeFirst() }
    var fractionPart = split.count == 2 ? String(split[1]) : ""
    while fractionPart.last == "0" { fractionPart.removeLast() }

    var result = integerPart
    if !fractionPart.isEmpty { result += "." + fractionPart }
    guard isGrammarSpelling(result) else {
      throw KlistError("a klist number cannot hold `\(spelling)`")
    }
    return negative ? "-" + result : result
  }

  /// Whether `text` is in the document's positional decimal grammar. The
  /// writer never emits hexadecimal spellings: a number has one numeric value,
  /// and positional decimal is the canonical spelling shared by every width.
  private static func isGrammarSpelling(_ text: String) -> Bool {
    guard !text.isEmpty else { return false }
    var index = text.startIndex
    var digits = 0
    while index < text.endIndex, text[index].isNumberASCII {
      digits += 1
      index = text.index(after: index)
    }
    guard digits > 0 else { return false }
    if index < text.endIndex, text[index] == "." {
      index = text.index(after: index)
      var fractionDigits = 0
      while index < text.endIndex, text[index].isNumberASCII {
        fractionDigits += 1
        index = text.index(after: index)
      }
      guard fractionDigits > 0 else { return false }
    }
    return index == text.endIndex
  }
}

/// Serializes output values into the XML document grammar.
enum KlistOutputWriter {
  static func document(root: KlistOutputNode) throws -> Data {
    var output = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<klist version=\"1\">\n"
    try write(root, key: nil, depth: 0, into: &output)
    output += "</klist>\n"
    return Data(output.utf8)
  }

  /// Converts one property-list-shaped value. `path` names where it was found
  /// when it has no representation.
  static func valueNode(_ value: Any, path: String) throws -> KlistOutputNode {
    // Foundation can bridge any NSNumber to Bool in a conditional cast, so
    // match a native Bool exactly before considering Foundation number types.
    if Swift.type(of: value) == Bool.self, let flag = value as? Bool {
      return .bool(flag)
    }
    // Match native integer and floating-point types by their exact dynamic
    // type before falling back to NSNumber. Conditional Foundation casts can
    // bridge both ways; the exact checks keep an NSNumber double from becoming
    // an integer while still making native values portable on corelibs
    // Foundation, whose NSNumber bridging is not Darwin's.
    if Swift.type(of: value) == Int.self, let integer = value as? Int { return .number(String(integer)) }
    if Swift.type(of: value) == Int8.self, let integer = value as? Int8 { return .number(String(integer)) }
    if Swift.type(of: value) == Int16.self, let integer = value as? Int16 { return .number(String(integer)) }
    if Swift.type(of: value) == Int32.self, let integer = value as? Int32 { return .number(String(integer)) }
    if Swift.type(of: value) == Int64.self, let integer = value as? Int64 { return .number(String(integer)) }
    if Swift.type(of: value) == UInt.self, let integer = value as? UInt { return .number(String(integer)) }
    if Swift.type(of: value) == UInt8.self, let integer = value as? UInt8 { return .number(String(integer)) }
    if Swift.type(of: value) == UInt16.self, let integer = value as? UInt16 { return .number(String(integer)) }
    if Swift.type(of: value) == UInt32.self, let integer = value as? UInt32 { return .number(String(integer)) }
    if Swift.type(of: value) == UInt64.self, let integer = value as? UInt64 { return .number(String(integer)) }
    if Swift.type(of: value) == Double.self, let real = value as? Double {
      return .number(try KlistNumber.real(real))
    }
    if Swift.type(of: value) == Float.self, let real = value as? Float {
      return .number(try KlistNumber.real(Double(real)))
    }
    if Swift.type(of: value) == Decimal.self, let decimal = value as? Decimal {
      return .number(try KlistNumber.decimal(decimal))
    }
    if let number = value as? NSNumber {
      if let flag = KlistNumber.boolean(number) { return .bool(flag) }
      return .number(try KlistNumber.number(number))
    }
    if let text = value as? String {
      return .string(text)
    }
    if let date = value as? Date {
      return .date(date)
    }
    if let bytes = value as? Data {
      return .data(bytes)
    }
    if let array = value as? [Any] {
      let output = KlistOutputArray()
      for (index, element) in array.enumerated() {
        output.elements.append(try valueNode(element, path: "\(path)[\(index)]"))
      }
      return .array(output)
    }
    if let dictionary = value as? [String: Any] {
      let output = KlistOutputDictionary()
      for (key, element) in dictionary {
        output.entries[key] = try valueNode(element, path: "\(path).\(key)")
      }
      return .dictionary(output)
    }
    throw KlistError(
      "a klist cannot hold \(type(of: value)) at \(path); use strings, booleans, numbers, dates, data, arrays and dictionaries"
    )
  }

  private static func write(_ node: KlistOutputNode, key: String?, depth: Int, into output: inout String) throws {
    if let key { try validateKey(key) }
    switch try resolved(node) {
    case .dictionary(let dictionary):
      if dictionary.entries.isEmpty {
        emptyElement("dict", key: key, depth: depth, into: &output)
      } else {
        openElement("dict", key: key, depth: depth, into: &output)
        for entryKey in dictionary.entries.keys.sorted() {
          guard let child = dictionary.entries[entryKey] else { continue }
          try write(child, key: entryKey, depth: depth + 1, into: &output)
        }
        closeElement("dict", depth: depth, into: &output)
      }
    case .array(let array):
      if array.elements.isEmpty {
        emptyElement("array", key: key, depth: depth, into: &output)
      } else {
        openElement("array", key: key, depth: depth, into: &output)
        for child in array.elements {
          try write(child, key: nil, depth: depth + 1, into: &output)
        }
        closeElement("array", depth: depth, into: &output)
      }
    case .string(let text):
      try validateString(text)
      leafElement("string", text: text, key: key, depth: depth, into: &output)
    case .number(let spelling):
      leafElement("number", text: spelling, key: key, depth: depth, into: &output)
    case .bool(let flag):
      emptyElement(flag ? "true" : "false", key: key, depth: depth, into: &output)
    case .date(let date):
      leafElement("date", text: try dateSpelling(date), key: key, depth: depth, into: &output)
    case .data(let bytes):
      leafElement("data", text: bytes.base64EncodedString(), key: key, depth: depth, into: &output)
    case .reference:
      throw KlistError("an encoder super reference did not produce a value")
    }
  }

  private static func resolved(_ node: KlistOutputNode) throws -> KlistOutputNode {
    var current = node
    var references = 0
    while case .reference(let context) = current {
      guard let next = context.node else {
        throw KlistError("an encoder super reference did not produce a value")
      }
      references += 1
      guard references < 100 else {
        throw KlistError("encoder super references form a cycle")
      }
      current = next
    }
    return current
  }

  /// Validates that `date` has the whole-second precision the date grammar
  /// carries. Called before typed encoding so the caller receives an
  /// `EncodingError` at the value rather than a serialization failure later.
  static func validateDate(_ date: Date) throws {
    _ = try dateSpelling(date)
  }

  private static func dateSpelling(_ date: Date) throws -> String {
    let seconds = date.timeIntervalSince1970
    guard seconds.rounded() == seconds else {
      throw KlistError("a klist date cannot hold fractional seconds")
    }
    let formatter = ISO8601DateFormatter()
    let spelling = formatter.string(from: date)
    guard spelling.count == 20, formatter.date(from: spelling) == date else {
      throw KlistError("a klist date must be a four-digit Gregorian year in UTC")
    }
    return spelling
  }

  private static func openElement(_ name: String, key: String?, depth: Int, into output: inout String) {
    output += padding(depth) + "<" + name + keyAttribute(key) + ">\n"
  }

  private static func closeElement(_ name: String, depth: Int, into output: inout String) {
    output += padding(depth) + "</" + name + ">\n"
  }

  private static func emptyElement(_ name: String, key: String?, depth: Int, into output: inout String) {
    output += padding(depth) + "<" + name + keyAttribute(key) + "/>\n"
  }

  private static func leafElement(_ name: String, text: String, key: String?, depth: Int, into output: inout String) {
    if text.isEmpty {
      emptyElement(name, key: key, depth: depth, into: &output)
    } else {
      output += padding(depth) + "<" + name + keyAttribute(key) + ">"
        + escaped(text) + "</" + name + ">\n"
    }
  }

  /// XML line-end normalization turns every carriage return in character
  /// data into a line feed before the parser sees it. Reject one instead of
  /// writing a document that reads back with a different string.
  static func validateString(_ text: String) throws {
    try validateXMLText(text, what: "a string value")
    if text.unicodeScalars.contains(where: { $0.value == 0x0D }) {
      throw KlistError("a klist string cannot hold a carriage return")
    }
  }

  /// Keys live in XML attributes. Attribute normalization turns tab and line
  /// characters into spaces even when the document itself is well formed, so
  /// writing them would not round-trip the key byte-for-byte.
  static func validateKey(_ key: String) throws {
    try validateXMLText(key, what: "a dictionary key")
    if key.unicodeScalars.contains(where: { $0.value == 0x09 || $0.value == 0x0A || $0.value == 0x0D }) {
      throw KlistError("a klist dictionary key cannot hold XML whitespace other than spaces")
    }
  }

  /// XML 1.0's character range. The klist entity set cannot represent the
  /// control characters outside it, so they are unencodable rather than input
  /// for a malformed document.
  private static func validateXMLText(_ text: String, what: String) throws {
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x09, 0x0A, 0x0D, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF:
        continue
      default:
        throw KlistError("XML cannot represent U+\(String(scalar.value, radix: 16)) in \(what)")
      }
    }
  }

  private static func keyAttribute(_ key: String?) -> String {
    guard let key else { return "" }
    return " key=\"" + escaped(key) + "\""
  }

  private static func padding(_ depth: Int) -> String {
    String(repeating: " ", count: depth * 4)
  }

  /// The five entities the format defines. Escaping all five in text as well
  /// as attributes keeps one canonical spelling for every string.
  private static func escaped(_ text: String) -> String {
    var output = ""
    for character in text {
      switch character {
      case "&": output += "&amp;"
      case "<": output += "&lt;"
      case ">": output += "&gt;"
      case "\"": output += "&quot;"
      case "'": output += "&apos;"
      default: output.append(character)
      }
    }
    return output
  }
}

private extension Character {
  /// Whether the character is an ASCII decimal digit. Keeping this local
  /// avoids Unicode decimal digits, which the klist number grammar excludes.
  var isNumberASCII: Bool {
    guard let ascii = asciiValue else { return false }
    return ascii >= 48 && ascii <= 57
  }
}
