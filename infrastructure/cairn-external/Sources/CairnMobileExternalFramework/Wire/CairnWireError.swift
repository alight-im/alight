import Foundation
import CairnAPIExternalFramework

/// A server answer that does not have the shape the app reads: a member is
/// missing or holds the wrong kind of value.
public struct CairnWireError: Error, Sendable, Equatable, CustomStringConvertible {
  /// The member that was missing or malformed, as a dotted path.
  public var member: String
  /// What the member was expected to hold.
  public var expected: String

  /// A failure to read `member`, which should have held `expected`.
  public init(member: String, expected: String) {
    self.member = member
    self.expected = expected
  }

  public var description: String {
    "the server's answer has no \(expected) at `\(member)`"
  }
}

/// Typed reads of the server's JSON answers. Each read names the member it
/// failed on, so a server whose answers changed shape says where.
extension JSONValue {
  func member(_ key: String) throws(CairnWireError) -> JSONValue {
    guard let value = self[key] else { throw CairnWireError(member: key, expected: "a value") }
    return value
  }

  func text(at key: String) throws(CairnWireError) -> String {
    guard let value = self[key]?.string else { throw CairnWireError(member: key, expected: "text") }
    return value
  }

  func unsigned(at key: String) throws(CairnWireError) -> UInt64 {
    guard let value = self[key]?.unsignedInteger else {
      throw CairnWireError(member: key, expected: "a whole number")
    }
    return value
  }

  func count(at key: String) throws(CairnWireError) -> Int {
    Int(clamping: try unsigned(at: key))
  }

  func elements(at key: String) throws(CairnWireError) -> [JSONValue] {
    guard let value = self[key]?.array else { throw CairnWireError(member: key, expected: "a list") }
    return value
  }

  /// The member as text, or nil when it is absent or null.
  func optionalText(_ key: String) -> String? {
    self[key]?.string
  }

  /// The member as a whole number, or nil when it is absent or null.
  func optionalUnsigned(_ key: String) -> UInt64? {
    self[key]?.unsignedInteger
  }

  /// The member as a Boolean, false when absent.
  func isSet(_ key: String) -> Bool {
    self[key]?.boolean ?? false
  }

  /// A list of text members.
  func texts(at key: String) -> [String] {
    self[key]?.array?.compactMap(\.string) ?? []
  }

  /// A Unix time in seconds as a date.
  func date(at key: String) throws(CairnWireError) -> Date {
    Date(timeIntervalSince1970: TimeInterval(try unsigned(at: key)))
  }
}
