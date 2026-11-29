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
    try reader.parse(data)
    return reader.result ?? [:]
  }
}

/// The XMLParser delegate that builds the value tree. The format puts
/// each dictionary entry's name in a `key` attribute; array elements
/// carry no key.
private final class Reader: NSObject, XMLParserDelegate {
  /// A container still collecting children.
  private enum Container {
    case dict([String: Any])
    case array([Any])
  }

  let source: String
  private var stack: [Container] = []
  private var text = ""
  private var leaf: (name: String, key: String?)?
  private var failure: KlistError?
  var result: [String: Any]?

  init(source: String) { self.source = source }

  func parse(_ data: Data) throws {
    let parser = XMLParser(data: data)
    parser.delegate = self
    parser.parse()
    if let failure { throw failure }
    if stack.count != 1, result == nil {
      throw KlistError("\(source): a klist holds exactly one top-level <dict>")
    }
  }

  func parser(_ parser: XMLParser, didStartElement element: String,
              namespaceURI: String?, qualifiedName: String?,
              attributes: [String: String] = [:]) {
    guard failure == nil else { return }
    text = ""
    switch element {
    case "klist":
      guard stack.isEmpty, result == nil else {
        failure = KlistError("\(source): <klist> is the document root")
        return
      }
      guard attributes["version"] == "1" else {
        failure = KlistError("\(source): expected <klist version=\"1\">")
        return
      }
      stack.append(.dict([:]))
    case "dict", "array":
      guard stack.last != nil else {
        failure = KlistError("\(source): <\(element)> outside <klist>")
        return
      }
      // The top-level container was already pushed by <klist>; nested
      // containers are new children of the element above them.
      stack.append(element == "dict" ? .dict([:]) : .array([]))
      if let key = attributes["key"] {
        // Remember the key on the stack via a marker: attach on close.
        keyed.append(key)
      } else {
        keyed.append(nil)
      }
    case "string", "number", "true", "false", "date", "data":
      guard stack.last != nil, leaf == nil else {
        failure = KlistError("\(source): <\(element)> outside a container")
        return
      }
      leaf = (element, attributes["key"])
    default:
      failure = KlistError("\(source): unknown element <\(element)>")
    }
  }

  /// Keys of nested containers still being filled, parallel to the
  /// containers above the root in `stack`.
  private var keyed: [String?] = []

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    text += string
  }

  func parser(_ parser: XMLParser, didEndElement element: String,
              namespaceURI: String?, qualifiedName: String?) {
    guard failure == nil else { return }
    switch element {
    case "klist":
      // The root <dict> was pushed with <klist>; nothing to do here —
      // the container closes on its own </dict>.
      break
    case "dict", "array":
      guard let container = stack.popLast() else {
        failure = KlistError("\(source): unexpected </\(element)>")
        return
      }
      let key = keyed.popLast() ?? nil
      let value: Any
      switch container {
      case .dict(let dict): value = dict
      case .array(let array): value = array
      }
      if stack.count == 1, case .dict = container, key == nil {
        // The document's top-level dictionary.
        result = value as? [String: Any]
      } else {
        attach(value, key: key, element: element)
      }
    case "string", "number", "true", "false", "date", "data":
      guard let leaf, leaf.name == element else {
        failure = KlistError("\(source): unexpected </\(element)>")
        return
      }
      let value = leafValue(element, text: text)
      self.leaf = nil
      guard let value else {
        failure = KlistError(
          "\(source): <\(element)> cannot hold `\(text)` (line \(parser.lineNumber))")
        return
      }
      attach(value, key: leaf.key, element: element)
    default:
      break
    }
  }

  /// The typed value of a leaf element's text. Nil means the text does
  /// not fit the element.
  private func leafValue(_ element: String, text: String) -> Any? {
    switch element {
    case "string": return text
    case "number":
      if let unsigned = UInt64(text.replacingOccurrences(of: "0x", with: ""), radix: 16),
         text.hasPrefix("0x") || text.hasPrefix("0X") {
        return NSNumber(value: unsigned)
      }
      if let integer = Int64(text) { return NSNumber(value: integer) }
      if let real = Double(text) { return NSNumber(value: real) }
      return nil
    case "true": return true
    case "false": return false
    case "date":
      return ISO8601DateFormatter().date(from: text)
    case "data":
      return Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines))
    default: return nil
    }
  }

  /// Places a completed value into the enclosing container: a `key` for
  /// dictionaries, no key for arrays.
  private func attach(_ value: Any, key: String?, element: String) {
    guard var parent = stack.popLast() else {
      failure = KlistError("\(source): <\(element)> with no container")
      return
    }
    switch parent {
    case .dict(var dict):
      guard let key else {
        failure = KlistError("\(source): <\(element)> in a <dict> needs a key attribute")
        return
      }
      dict[key] = value
      parent = .dict(dict)
    case .array(var array):
      guard key == nil else {
        failure = KlistError("\(source): <\(element)> in an <array> takes no key")
        return
      }
      array.append(value)
      parent = .array(array)
    }
    stack.append(parent)
  }

  func parser(_ parser: XMLParser, parseErrorOccurred error: any Error) {
    failure = KlistError(
      "\(source): \(error.localizedDescription) (line \(parser.lineNumber))"
    )
  }
}
