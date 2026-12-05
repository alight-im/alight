import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A klist parse failure: malformed XML, a missing `key` attribute where
/// a dictionary needs one, or a value that does not fit its element.
public struct KlistError: Error, Sendable, CustomStringConvertible {
  /// What went wrong, with the line and column when the XML parser
  /// reported them.
  public var detail: String

  /// Creates an error describing `detail`.
  public init(_ detail: String) { self.detail = detail }

  public var description: String { detail }
}

/// Reads `.klist` files — the KiOS property list: XML with a
/// `<klist version="1">` root whose `<dict>` holds elements keyed by a
/// `key` attribute (`<string key="Name">value</string>`,
/// `<number key="Build">412</number>`, `<true key="On"/>`,
/// `<array key="…">`, `<data key="…">`).
///
/// Produces the same shape `PropertyListSerialization` returns —
/// `String`, `NSNumber`, `Bool`, `Date`, `Data`, `[Any]` and
/// `[String: Any]` — so consumers treat klists and plists alike.
public enum Klist {
  /// The top-level dictionary of the klist at `url`.
  public static func dictionary(at url: URL) throws -> [String: Any] {
    guard let data = FileManager.default.contents(atPath: url.path) else {
      throw KlistError("\(url.path) does not exist")
    }
    return try dictionary(data: data, source: url.path)
  }

  /// The top-level dictionary of klist `data`. `source` names the input
  /// in error messages.
  public static func dictionary(data: Data, source: String = "klist") throws -> [String: Any] {
    let reader = Reader(source: source)
    return try reader.parse(data)
  }
}

/// The XMLParser delegate that builds the value tree. The format puts
/// each dictionary entry's name in a `key` attribute; array elements
/// carry no key.
private final class Reader: NSObject, XMLParserDelegate {
  /// A container still collecting children, with the key it will have in
  /// its own enclosing dictionary.
  private enum Container {
    case dict([String: Any], key: String?)
    case array([Any], key: String?)
  }

  private static let valueElements: Set<String> = [
    "dict", "array", "string", "number", "true", "false", "date", "data",
  ]

  let source: String
  private let iso8601 = ISO8601DateFormatter()
  private var insideDocument = false
  private var documentEnded = false
  private var containers: [Container] = []
  private var text = ""
  private var leaf: (name: String, key: String?)?
  private var rootValueCompleted = false
  private var failure: KlistError?

  init(source: String) { self.source = source }

  func parse(_ data: Data) throws -> [String: Any] {
    let parser = XMLParser(data: data)
    parser.delegate = self
    let parsed = parser.parse()
    if failure == nil, !parsed {
      let detail = parser.parserError?.localizedDescription ?? "malformed XML"
      failure = KlistError("\(source): \(detail) (line \(parser.lineNumber))")
    }
    if let failure { throw failure }
    guard documentEnded, rootValueCompleted else {
      throw KlistError("\(source): a klist holds exactly one top-level value")
    }
    guard let result else {
      throw KlistError("\(source): Klist.dictionary requires a top-level <dict>")
    }
    return result
  }

  private var result: [String: Any]?

  func parser(_ parser: XMLParser, didStartElement element: String,
              namespaceURI: String?, qualifiedName: String?,
              attributes: [String: String] = [:]) {
    guard failure == nil else { return }
    if element == "klist" {
      guard !insideDocument, !documentEnded, containers.isEmpty, leaf == nil, !rootValueCompleted else {
        failure = KlistError("\(source): <klist> is the document root")
        return
      }
      guard attributes.count == 1, attributes["version"] == "1" else {
        failure = KlistError("\(source): expected <klist version=\"1\">")
        return
      }
      insideDocument = true
      return
    }

    guard insideDocument, !documentEnded else {
      failure = KlistError("\(source): <\(element)> outside <klist>")
      return
    }
    guard Self.valueElements.contains(element) else {
      failure = KlistError("\(source): unknown element <\(element)>")
      return
    }
    guard leaf == nil else {
      failure = KlistError("\(source): <\(element)> inside <\(leaf?.name ?? "value")>")
      return
    }
    guard attributes.keys.allSatisfy({ $0 == "key" }) else {
      failure = KlistError("\(source): <\(element)> has an unknown attribute")
      return
    }

    let key = attributes["key"]
    if let parent = containers.last {
      switch parent {
      case .dict:
        guard key != nil else {
          failure = KlistError("\(source): <\(element)> in a <dict> needs a key attribute")
          return
        }
      case .array:
        guard key == nil else {
          failure = KlistError("\(source): <\(element)> in an <array> takes no key")
          return
        }
      }
    } else {
      guard !rootValueCompleted else {
        failure = KlistError("\(source): a klist holds exactly one top-level value")
        return
      }
      guard key == nil else {
        failure = KlistError("\(source): the top-level value takes no key")
        return
      }
    }

    switch element {
    case "dict":
      containers.append(.dict([:], key: key))
    case "array":
      containers.append(.array([], key: key))
    default:
      text = ""
      leaf = (element, key)
    }
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    handleCharacters(string)
  }

  func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
    handleCharacters(String(decoding: CDATABlock, as: UTF8.self))
  }

  /// Characters are significant inside a leaf. Outside one, the format
  /// permits only XML whitespace between elements.
  private func handleCharacters(_ string: String) {
    guard failure == nil else { return }
    if leaf != nil {
      text += string
    } else if string.contains(where: { !isXMLWhitespace($0) }) {
      failure = KlistError("\(source): text outside a value element")
    }
  }

  func parser(_ parser: XMLParser, didEndElement element: String,
              namespaceURI: String?, qualifiedName: String?) {
    guard failure == nil else { return }
    if element == "klist" {
      guard insideDocument, !documentEnded, containers.isEmpty, leaf == nil else {
        failure = KlistError("\(source): malformed </klist>")
        return
      }
      guard rootValueCompleted else {
        failure = KlistError("\(source): a klist holds exactly one top-level value")
        return
      }
      insideDocument = false
      documentEnded = true
      return
    }

    guard insideDocument else {
      failure = KlistError("\(source): unexpected </\(element)>")
      return
    }

    switch element {
    case "dict", "array":
      guard let container = containers.popLast() else {
        failure = KlistError("\(source): unexpected </\(element)>")
        return
      }
      let value: Any
      let key: String?
      switch container {
      case .dict(let dict, let containerKey):
        guard element == "dict" else {
          failure = KlistError("\(source): unexpected </\(element)>")
          return
        }
        value = dict
        key = containerKey
      case .array(let array, let containerKey):
        guard element == "array" else {
          failure = KlistError("\(source): unexpected </\(element)>")
          return
        }
        value = array
        key = containerKey
      }
      attach(value, key: key, element: element)
    case "string", "number", "true", "false", "date", "data":
      guard let openLeaf = leaf, openLeaf.name == element else {
        failure = KlistError("\(source): unexpected </\(element)>")
        return
      }
      leaf = nil
      guard let value = leafValue(element, text: text) else {
        failure = KlistError(
          "\(source): <\(element)> cannot hold `\(text)` (line \(parser.lineNumber))")
        return
      }
      attach(value, key: openLeaf.key, element: element)
    default:
      break
    }
  }

  /// The typed value of a leaf element's text. Nil means the text does
  /// not fit the element.
  private func leafValue(_ element: String, text: String) -> Any? {
    switch element {
    case "string": return text
    case "number": return numberValue(text)
    case "true":
      guard text.isEmpty else { return nil }
      return true
    case "false":
      guard text.isEmpty else { return nil }
      return false
    case "date": return dateValue(text)
    case "data": return dataValue(text)
    default: return nil
    }
  }

  /// A number is decimal with an optional sign and optional fractional
  /// digits, or lowercase `0x` followed by up to sixteen hexadecimal digits.
  /// Integers that fit keep their exact integer representation; other
  /// decimal values use the most exact Foundation representation available.
  private func numberValue(_ text: String) -> NSNumber? {
    guard !text.isEmpty else { return nil }

    if text.hasPrefix("0x") {
      let digits = text.dropFirst(2)
      guard !digits.isEmpty, digits.count <= 16, digits.allSatisfy(isASCIIHexDigit),
            let unsigned = UInt64(digits, radix: 16) else { return nil }
      return NSNumber(value: unsigned)
    }

    var index = text.startIndex
    let negative = text[index] == "-"
    if text[index] == "+" || text[index] == "-" {
      index = text.index(after: index)
    }
    let magnitudeStart = index

    var integerDigits = 0
    while index < text.endIndex, isASCIIDigit(text[index]) {
      integerDigits += 1
      index = text.index(after: index)
    }
    guard integerDigits > 0 else { return nil }

    var hasFraction = false
    if index < text.endIndex, text[index] == "." {
      hasFraction = true
      index = text.index(after: index)
      var fractionDigits = 0
      while index < text.endIndex, isASCIIDigit(text[index]) {
        fractionDigits += 1
        index = text.index(after: index)
      }
      guard fractionDigits > 0 else { return nil }
    }
    guard index == text.endIndex else { return nil }

    if !hasFraction {
      if negative, let integer = Int64(text) {
        return NSNumber(value: integer)
      }
      if !negative, let unsigned = UInt64(String(text[magnitudeStart..<text.endIndex])) {
        return NSNumber(value: unsigned)
      }
    }
    if let decimal = Decimal(string: text, locale: nil) {
      return NSDecimalNumber(decimal: decimal)
    }
    guard let real = Double(text), real.isFinite else { return nil }
    return NSNumber(value: real)
  }

  /// A date is exactly `YYYY-MM-DDTHH:MM:SSZ`, with a real Gregorian
  /// calendar date and a time of day ISO8601DateFormatter can represent.
  private func dateValue(_ text: String) -> Date? {
    let characters = Array(text)
    guard characters.count == 20 else { return nil }
    for (offset, character) in characters.enumerated() {
      switch offset {
      case 4, 7:
        guard character == "-" else { return nil }
      case 10:
        guard character == "T" else { return nil }
      case 13, 16:
        guard character == ":" else { return nil }
      case 19:
        guard character == "Z" else { return nil }
      default:
        guard isASCIIDigit(character) else { return nil }
      }
    }

    func component(_ range: ClosedRange<Int>) -> Int {
      range.reduce(0) { value, offset in
        value * 10 + Int(characters[offset].asciiValue ?? 48) - 48
      }
    }
    let year = component(0...3)
    let month = component(5...6)
    let day = component(8...9)
    let hour = component(11...12)
    let minute = component(14...15)
    let second = component(17...18)
    let leapYear = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    let daysInMonth = [31, leapYear ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    guard month >= 1, month <= 12, day >= 1, day <= daysInMonth[month - 1],
          hour <= 23, minute <= 59, second <= 59 else { return nil }
    return iso8601.date(from: text)
  }

  /// Padded base64: a multiple of four characters, only the base64 alphabet,
  /// and at most two trailing padding characters.
  private func dataValue(_ text: String) -> Data? {
    guard text.count % 4 == 0 else { return nil }
    var padding = 0
    for character in text.reversed() {
      if character != "=" { break }
      padding += 1
    }
    guard padding <= 2 else { return nil }
    let contentEnd = text.index(text.endIndex, offsetBy: -padding)
    guard text[..<contentEnd].allSatisfy(isBase64Digit),
          text[contentEnd...].allSatisfy({ $0 == "=" }) else { return nil }
    return Data(base64Encoded: text)
  }

  /// Places a completed value into the enclosing container: a unique `key`
  /// for dictionaries, no key for arrays. With no container left this is
  /// the document's one top-level value.
  private func attach(_ value: Any, key: String?, element: String) {
    guard !containers.isEmpty else {
      rootValueCompleted = true
      guard key == nil, let dict = value as? [String: Any] else {
        failure = KlistError("\(source): Klist.dictionary requires a top-level <dict>")
        return
      }
      result = dict
      return
    }

    var parent = containers.removeLast()
    switch parent {
    case .dict(var dict, let parentKey):
      guard let key else {
        failure = KlistError("\(source): <\(element)> in a <dict> needs a key attribute")
        return
      }
      guard dict[key] == nil else {
        failure = KlistError("\(source): duplicate key `\(key)` in a <dict>")
        return
      }
      dict[key] = value
      parent = .dict(dict, key: parentKey)
    case .array(var array, let parentKey):
      guard key == nil else {
        failure = KlistError("\(source): <\(element)> in an <array> takes no key")
        return
      }
      array.append(value)
      parent = .array(array, key: parentKey)
    }
    containers.append(parent)
  }

  func parser(_ parser: XMLParser, parseErrorOccurred error: any Error) {
    failure = KlistError(
      "\(source): \(error.localizedDescription) (line \(parser.lineNumber))"
    )
  }
}

private func isXMLWhitespace(_ character: Character) -> Bool {
  switch character {
  case " ", "\t", "\r", "\n": return true
  default: return false
  }
}

private func isASCIIDigit(_ character: Character) -> Bool {
  guard let ascii = character.asciiValue else { return false }
  return ascii >= 48 && ascii <= 57
}

private func isASCIIHexDigit(_ character: Character) -> Bool {
  guard let ascii = character.asciiValue else { return false }
  return (ascii >= 48 && ascii <= 57) || (ascii >= 65 && ascii <= 70) || (ascii >= 97 && ascii <= 102)
}

private func isBase64Digit(_ character: Character) -> Bool {
  guard let ascii = character.asciiValue else { return false }
  return (ascii >= 48 && ascii <= 57) || (ascii >= 65 && ascii <= 90) || (ascii >= 97 && ascii <= 122)
    || character == "+" || character == "/"
}
