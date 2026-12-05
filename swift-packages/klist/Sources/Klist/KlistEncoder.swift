import Foundation

/// Encodes an `Encodable` value as a canonical `.klist` document.
///
/// Structured values become dictionaries and arrays; strings, booleans,
/// numbers, `Date` and `Data` become their native klist elements. Nil has no
/// klist representation, so optional properties are encoded with
/// `encodeIfPresent` and an explicit nil is an encoding error. The encoded
/// root must be keyed, matching ``KlistDecoder`` and the manifest documents
/// packaging consumes.
public struct KlistEncoder: Sendable {
  /// Creates an encoder.
  public init() {}

  /// The canonical klist document for `value`.
  ///
  /// - Throws: `EncodingError` when `value` is nil, non-keyed at the root or
  ///   contains a value the klist grammar cannot represent, or ``KlistError``
  ///   when serialization itself cannot complete.
  public func encode<Value: Encodable>(_ value: Value) throws -> Data {
    let node = try KlistEncoding.node(for: value, codingPath: [])
    guard case .dictionary = node else {
      throw EncodingError.invalidValue(value, .init(
        codingPath: [], debugDescription: "a typed klist document encodes a keyed root"
      ))
    }
    return try KlistOutputWriter.document(root: node)
  }
}

/// Shared failure state for the encoder and containers. Some Codable container
/// requirements cannot throw (nested-container creation, for example); they
/// record here and the enclosing encode raises before producing a document.
final class KlistEncodingState {
  var failure: EncodingError?

  func record(_ error: EncodingError) {
    if failure == nil { failure = error }
  }
}

/// Helpers every encoding container shares.
enum KlistEncoding {
  static func node<Value: Encodable>(for value: Value, codingPath: [any CodingKey]) throws -> KlistOutputNode {
    if let date = value as? Date {
      do {
        try KlistOutputWriter.validateDate(date)
      } catch {
        throw invalidValue(value, codingPath: codingPath, "a klist date must land on a whole second")
      }
      return .date(date)
    }
    if let data = value as? Data { return .data(data) }
    if let decimal = value as? Decimal { return .number(try KlistNumber.decimal(decimal)) }

    let state = KlistEncodingState()
    let context = KlistEncodingContext()
    let encoder = KlistEncodingEncoder(context: context, codingPath: codingPath, state: state)
    try value.encode(to: encoder)
    if let failure = state.failure { throw failure }
    guard let node = context.node else {
      throw invalidValue(value, codingPath: codingPath, "the value encoded nothing")
    }
    return node
  }

  static func invalidValue<Value>(
    _ value: Value, codingPath: [any CodingKey], _ description: String
  ) -> EncodingError {
    .invalidValue(value, .init(codingPath: codingPath, debugDescription: description))
  }

  static func realNumber<Value>(_ value: Value, _ real: Double, codingPath: [any CodingKey]) throws -> KlistOutputNode {
    do {
      return .number(try KlistNumber.real(real))
    } catch {
      throw invalidValue(value, codingPath: codingPath, "a klist number must be finite")
    }
  }

  static func stringNode(_ value: String, codingPath: [any CodingKey]) throws -> KlistOutputNode {
    do {
      try KlistOutputWriter.validateString(value)
    } catch {
      throw invalidValue(value, codingPath: codingPath, "XML cannot represent this string without changing it")
    }
    return .string(value)
  }
}

/// The `Encoder` passed to an `Encodable` implementation.
final class KlistEncodingEncoder: Encoder {
  let context: KlistEncodingContext
  var codingPath: [any CodingKey]
  let state: KlistEncodingState

  var userInfo: [CodingUserInfoKey: Any] { [:] }

  init(context: KlistEncodingContext, codingPath: [any CodingKey], state: KlistEncodingState) {
    self.context = context
    self.codingPath = codingPath
    self.state = state
  }

  func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
    let dictionary = KlistOutputDictionary()
    claim(.dictionary(dictionary), type: type)
    return KeyedEncodingContainer(KlistKeyedEncodingContainer<Key>(
      dictionary: dictionary, codingPath: codingPath, state: state
    ))
  }

  func unkeyedContainer() -> any UnkeyedEncodingContainer {
    let array = KlistOutputArray()
    claim(.array(array), type: [Any].self)
    return KlistUnkeyedEncodingContainer(array: array, codingPath: codingPath, state: state)
  }

  func singleValueContainer() -> any SingleValueEncodingContainer {
    KlistSingleValueEncodingContainer(encoder: self)
  }

  private func claim<Type>(_ node: KlistOutputNode, type: Type) {
    guard context.node == nil else {
      state.record(EncodingError.invalidValue(type, .init(
        codingPath: codingPath, debugDescription: "one value cannot encode two root containers"
      )))
      return
    }
    context.node = node
  }
}

/// A keyed container building a dictionary node.
struct KlistKeyedEncodingContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {
  let dictionary: KlistOutputDictionary
  var codingPath: [any CodingKey]
  let state: KlistEncodingState

  mutating func encodeNil(forKey key: Key) throws {
    throw nilError(key)
  }

  mutating func encode(_ value: Bool, forKey key: Key) throws { try put(.bool(value), forKey: key) }
  mutating func encode(_ value: String, forKey key: Key) throws {
    try put(KlistEncoding.stringNode(value, codingPath: codingPath + [key]), forKey: key)
  }
  mutating func encode(_ value: Double, forKey key: Key) throws {
    try put(KlistEncoding.realNumber(value, value, codingPath: codingPath + [key]), forKey: key)
  }
  mutating func encode(_ value: Float, forKey key: Key) throws {
    try put(KlistEncoding.realNumber(value, Double(value), codingPath: codingPath + [key]), forKey: key)
  }
  mutating func encode(_ value: Int, forKey key: Key) throws { try put(.number(String(value)), forKey: key) }
  mutating func encode(_ value: Int8, forKey key: Key) throws { try put(.number(String(value)), forKey: key) }
  mutating func encode(_ value: Int16, forKey key: Key) throws { try put(.number(String(value)), forKey: key) }
  mutating func encode(_ value: Int32, forKey key: Key) throws { try put(.number(String(value)), forKey: key) }
  mutating func encode(_ value: Int64, forKey key: Key) throws { try put(.number(String(value)), forKey: key) }
  mutating func encode(_ value: UInt, forKey key: Key) throws { try put(.number(String(value)), forKey: key) }
  mutating func encode(_ value: UInt8, forKey key: Key) throws { try put(.number(String(value)), forKey: key) }
  mutating func encode(_ value: UInt16, forKey key: Key) throws { try put(.number(String(value)), forKey: key) }
  mutating func encode(_ value: UInt32, forKey key: Key) throws { try put(.number(String(value)), forKey: key) }
  mutating func encode(_ value: UInt64, forKey key: Key) throws { try put(.number(String(value)), forKey: key) }

  mutating func encode<Value: Encodable>(_ value: Value, forKey key: Key) throws {
    try put(KlistEncoding.node(for: value, codingPath: codingPath + [key]), forKey: key)
  }

  mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key)
    -> KeyedEncodingContainer<NestedKey>
  {
    let child = KlistOutputDictionary()
    do {
      try put(.dictionary(child), forKey: key)
    } catch let error as EncodingError {
      state.record(error)
    } catch {
      state.record(KlistEncoding.invalidValue(type, codingPath: codingPath + [key], "could not nest a keyed container"))
    }
    return KeyedEncodingContainer(KlistKeyedEncodingContainer<NestedKey>(
      dictionary: child, codingPath: codingPath + [key], state: state
    ))
  }

  mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
    let child = KlistOutputArray()
    do {
      try put(.array(child), forKey: key)
    } catch let error as EncodingError {
      state.record(error)
    } catch {
      state.record(KlistEncoding.invalidValue(key.stringValue, codingPath: codingPath + [key], "could not nest an array"))
    }
    return KlistUnkeyedEncodingContainer(array: child, codingPath: codingPath + [key], state: state)
  }

  mutating func superEncoder() -> any Encoder {
    guard let key = Key(stringValue: "super") else {
      state.record(KlistEncoding.invalidValue(
        "super", codingPath: codingPath, "the coding key type cannot represent super"
      ))
      return KlistEncodingEncoder(context: KlistEncodingContext(), codingPath: codingPath, state: state)
    }
    return superEncoder(forKey: key)
  }

  mutating func superEncoder(forKey key: Key) -> any Encoder {
    let context = KlistEncodingContext()
    do {
      try put(.reference(context), forKey: key)
    } catch let error as EncodingError {
      state.record(error)
    } catch {
      state.record(KlistEncoding.invalidValue(key.stringValue, codingPath: codingPath + [key], "could not encode super"))
    }
    return KlistEncodingEncoder(context: context, codingPath: codingPath + [key], state: state)
  }

  private func put(_ node: KlistOutputNode, forKey key: Key) throws {
    do {
      try KlistOutputWriter.validateKey(key.stringValue)
    } catch {
      throw KlistEncoding.invalidValue(
        key.stringValue, codingPath: codingPath + [key], "XML cannot represent this key without changing it"
      )
    }
    guard dictionary.entries[key.stringValue] == nil else {
      throw KlistEncoding.invalidValue(key.stringValue, codingPath: codingPath + [key], "the coding key is encoded twice")
    }
    dictionary.entries[key.stringValue] = node
  }

  private func nilError(_ key: Key) -> EncodingError {
    KlistEncoding.invalidValue(Optional<String>.none as Any, codingPath: codingPath + [key], "klist has no null value")
  }
}

/// An unkeyed container building an array node.
struct KlistUnkeyedEncodingContainer: UnkeyedEncodingContainer {
  let array: KlistOutputArray
  var codingPath: [any CodingKey]
  let state: KlistEncodingState

  var count: Int { array.elements.count }

  mutating func encodeNil() throws {
    throw KlistEncoding.invalidValue(Optional<String>.none as Any, codingPath: codingPath, "klist has no null value")
  }

  mutating func encode(_ value: Bool) throws { array.elements.append(.bool(value)) }
  mutating func encode(_ value: String) throws {
    array.elements.append(try KlistEncoding.stringNode(value, codingPath: elementPath))
  }
  mutating func encode(_ value: Double) throws {
    array.elements.append(try KlistEncoding.realNumber(value, value, codingPath: elementPath))
  }
  mutating func encode(_ value: Float) throws {
    array.elements.append(try KlistEncoding.realNumber(value, Double(value), codingPath: elementPath))
  }
  mutating func encode(_ value: Int) throws { array.elements.append(.number(String(value))) }
  mutating func encode(_ value: Int8) throws { array.elements.append(.number(String(value))) }
  mutating func encode(_ value: Int16) throws { array.elements.append(.number(String(value))) }
  mutating func encode(_ value: Int32) throws { array.elements.append(.number(String(value))) }
  mutating func encode(_ value: Int64) throws { array.elements.append(.number(String(value))) }
  mutating func encode(_ value: UInt) throws { array.elements.append(.number(String(value))) }
  mutating func encode(_ value: UInt8) throws { array.elements.append(.number(String(value))) }
  mutating func encode(_ value: UInt16) throws { array.elements.append(.number(String(value))) }
  mutating func encode(_ value: UInt32) throws { array.elements.append(.number(String(value))) }
  mutating func encode(_ value: UInt64) throws { array.elements.append(.number(String(value))) }

  mutating func encode<Value: Encodable>(_ value: Value) throws {
    array.elements.append(try KlistEncoding.node(for: value, codingPath: elementPath))
  }

  mutating func nestedContainer<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
    let child = KlistOutputDictionary()
    array.elements.append(.dictionary(child))
    return KeyedEncodingContainer(KlistKeyedEncodingContainer<Key>(
      dictionary: child, codingPath: elementPath, state: state
    ))
  }

  mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
    let child = KlistOutputArray()
    array.elements.append(.array(child))
    return KlistUnkeyedEncodingContainer(array: child, codingPath: elementPath, state: state)
  }

  mutating func superEncoder() -> any Encoder {
    let context = KlistEncodingContext()
    array.elements.append(.reference(context))
    return KlistEncodingEncoder(context: context, codingPath: elementPath, state: state)
  }

  private var elementPath: [any CodingKey] {
    codingPath + [KlistIndex(count)]
  }
}

/// A single-value container writing into its encoder's context.
struct KlistSingleValueEncodingContainer: SingleValueEncodingContainer {
  let encoder: KlistEncodingEncoder

  var codingPath: [any CodingKey] { encoder.codingPath }

  mutating func encodeNil() throws {
    throw KlistEncoding.invalidValue(Optional<String>.none as Any, codingPath: codingPath, "klist has no null value")
  }

  mutating func encode(_ value: Bool) throws { try put(.bool(value), value) }
  mutating func encode(_ value: String) throws {
    try put(KlistEncoding.stringNode(value, codingPath: codingPath), value)
  }
  mutating func encode(_ value: Double) throws {
    try put(KlistEncoding.realNumber(value, value, codingPath: codingPath), value)
  }
  mutating func encode(_ value: Float) throws {
    try put(KlistEncoding.realNumber(value, Double(value), codingPath: codingPath), value)
  }
  mutating func encode(_ value: Int) throws { try put(.number(String(value)), value) }
  mutating func encode(_ value: Int8) throws { try put(.number(String(value)), value) }
  mutating func encode(_ value: Int16) throws { try put(.number(String(value)), value) }
  mutating func encode(_ value: Int32) throws { try put(.number(String(value)), value) }
  mutating func encode(_ value: Int64) throws { try put(.number(String(value)), value) }
  mutating func encode(_ value: UInt) throws { try put(.number(String(value)), value) }
  mutating func encode(_ value: UInt8) throws { try put(.number(String(value)), value) }
  mutating func encode(_ value: UInt16) throws { try put(.number(String(value)), value) }
  mutating func encode(_ value: UInt32) throws { try put(.number(String(value)), value) }
  mutating func encode(_ value: UInt64) throws { try put(.number(String(value)), value) }

  mutating func encode<Value: Encodable>(_ value: Value) throws {
    try put(KlistEncoding.node(for: value, codingPath: codingPath), value)
  }

  private func put<Value>(_ node: KlistOutputNode, _ value: Value) throws {
    guard encoder.context.node == nil else {
      throw KlistEncoding.invalidValue(value, codingPath: codingPath, "one value cannot encode two single values")
    }
    encoder.context.node = node
  }
}
