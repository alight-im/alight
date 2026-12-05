import Foundation

/// Decodes a `Decodable` type from a `.klist` file, over the values
/// ``Klist`` reads: dict keys are coding keys, an absent key decodes an
/// optional as nil, numbers decode as any integer or floating-point type
/// they fit, strings as `String`, data as `Data`, dates as `Date`.
public struct KlistDecoder: Sendable {
  public init() {}

  /// `type` from the klist `data`; `source` names the input in errors.
  ///
  /// - Throws: ``KlistError`` for a malformed klist, or a `DecodingError`
  ///   naming the key path that does not fit `type`.
  public func decode<Value: Decodable>(_ type: Value.Type, from data: Data, source: String = "klist") throws -> Value {
    try Value(from: KlistValueDecoder(value: try Klist.dictionary(data: data, source: source), codingPath: []))
  }
}

/// Decodes one value of a klist.
struct KlistValueDecoder: Decoder, SingleValueDecodingContainer {
  let value: Any
  let codingPath: [any CodingKey]
  var userInfo: [CodingUserInfoKey: Any] { [:] }

  func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
    guard let entries = value as? [String: Any] else { throw mismatch("a dict") }
    return KeyedDecodingContainer(KlistKeyedContainer<Key>(entries: entries, codingPath: codingPath))
  }

  func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
    guard let elements = value as? [Any] else { throw mismatch("an array") }
    return KlistUnkeyedContainer(elements: elements, codingPath: codingPath)
  }

  func singleValueContainer() throws -> any SingleValueDecodingContainer { self }

  func mismatch(_ expected: String) -> DecodingError {
    .typeMismatch(Any.self, .init(codingPath: codingPath, debugDescription: "expected \(expected), found \(value)"))
  }

  func decodeNil() -> Bool { false }

  func decode(_ type: Bool.Type) throws -> Bool {
    // Foundation's conditional casts can bridge a numeric NSNumber to Bool.
    // A klist boolean is the reader's own Bool value; a number element is not one.
    guard Swift.type(of: value) == Bool.self, let flag = value as? Bool else {
      throw mismatch("<true/> or <false/>")
    }
    return flag
  }

  func decode(_ type: String.Type) throws -> String {
    guard let text = value as? String else { throw mismatch("a string") }
    return text
  }

  func decode(_ type: Double.Type) throws -> Double {
    guard let number = numberValue else { throw mismatch("a number") }
    return number.doubleValue
  }

  func decode(_ type: Float.Type) throws -> Float { Float(try decode(Double.self)) }

  /// A number element's value. The reader stores booleans as Bool, which
  /// Foundation's conditional casts can bridge to NSNumber; that bridge must
  /// not make a boolean element decodable as a number.
  private var numberValue: NSNumber? {
    guard Swift.type(of: value) != Bool.self else { return nil }
    return value as? NSNumber
  }

  private func integer<Integer: FixedWidthInteger>(_ type: Integer.Type) throws -> Integer {
    // Only a whole number that fits: 0.75 is not an integer, and is never cut to 0.
    guard let number = numberValue else { throw mismatch("a number") }
    if NSNumber(value: number.int64Value) == number, let integer = Integer(exactly: number.int64Value) { return integer }
    if NSNumber(value: number.uint64Value) == number, let integer = Integer(exactly: number.uint64Value) { return integer }
    throw mismatch("a whole number that fits \(Integer.self)")
  }

  func decode(_ type: Int.Type) throws -> Int { try integer(type) }
  func decode(_ type: Int8.Type) throws -> Int8 { try integer(type) }
  func decode(_ type: Int16.Type) throws -> Int16 { try integer(type) }
  func decode(_ type: Int32.Type) throws -> Int32 { try integer(type) }
  func decode(_ type: Int64.Type) throws -> Int64 { try integer(type) }
  func decode(_ type: UInt.Type) throws -> UInt { try integer(type) }
  func decode(_ type: UInt8.Type) throws -> UInt8 { try integer(type) }
  func decode(_ type: UInt16.Type) throws -> UInt16 { try integer(type) }
  func decode(_ type: UInt32.Type) throws -> UInt32 { try integer(type) }
  func decode(_ type: UInt64.Type) throws -> UInt64 { try integer(type) }

  func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
    if type == Data.self || type == Date.self {
      guard let leaf = value as? Value else { throw mismatch("\(Value.self)") }
      return leaf
    }
    if type == Decimal.self {
      guard let number = numberValue else { throw mismatch("a number") }
      guard let decimal = number.decimalValue as? Value else { throw mismatch("a decimal number") }
      return decimal
    }
    return try Value(from: self)
  }
}

/// A dict's entries by key.
struct KlistKeyedContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
  let entries: [String: Any]
  let codingPath: [any CodingKey]

  var allKeys: [Key] { entries.keys.compactMap(Key.init(stringValue:)) }

  func contains(_ key: Key) -> Bool { entries[key.stringValue] != nil }

  func decodeNil(forKey key: Key) throws -> Bool { entries[key.stringValue] == nil }

  func decode<Value: Decodable>(_ type: Value.Type, forKey key: Key) throws -> Value {
    try decoder(key).decode(type)
  }

  func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key) throws
    -> KeyedDecodingContainer<NestedKey>
  {
    try decoder(key).container(keyedBy: type)
  }

  func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
    try decoder(key).unkeyedContainer()
  }

  func superDecoder() throws -> any Decoder { KlistValueDecoder(value: entries, codingPath: codingPath) }

  func superDecoder(forKey key: Key) throws -> any Decoder { try decoder(key) }

  private func decoder(_ key: Key) throws -> KlistValueDecoder {
    guard let value = entries[key.stringValue] else {
      throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "the klist has no \(key.stringValue)"))
    }
    return KlistValueDecoder(value: value, codingPath: codingPath + [key])
  }
}

/// An array's elements, in order.
struct KlistUnkeyedContainer: UnkeyedDecodingContainer {
  let elements: [Any]
  let codingPath: [any CodingKey]
  private(set) var currentIndex = 0

  init(elements: [Any], codingPath: [any CodingKey]) {
    self.elements = elements
    self.codingPath = codingPath
  }

  var count: Int? { elements.count }
  var isAtEnd: Bool { currentIndex >= elements.count }

  mutating func decodeNil() throws -> Bool { false }

  mutating func decode<Value: Decodable>(_ type: Value.Type) throws -> Value { try next().decode(type) }

  mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type) throws
    -> KeyedDecodingContainer<NestedKey>
  {
    try next().container(keyedBy: type)
  }

  mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer { try next().unkeyedContainer() }

  mutating func superDecoder() throws -> any Decoder { try next() }

  private mutating func next() throws -> KlistValueDecoder {
    guard !isAtEnd else {
      throw DecodingError.valueNotFound(Any.self, .init(codingPath: codingPath, debugDescription: "the array has no more elements"))
    }
    defer { currentIndex += 1 }
    return KlistValueDecoder(value: elements[currentIndex], codingPath: codingPath + [KlistIndex(currentIndex)])
  }
}

/// An array index in a coding path.
struct KlistIndex: CodingKey {
  var stringValue: String
  var intValue: Int?

  init(_ index: Int) {
    stringValue = String(index)
    intValue = index
  }

  init?(stringValue: String) {
    self.stringValue = stringValue
    intValue = Int(stringValue)
  }

  init?(intValue: Int) { self.init(intValue) }
}
