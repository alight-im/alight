import Foundation

/// Encodes and decodes standalone `KtenValue` trees in Kten's stable binary format.
///
/// The format starts with a five-byte marker and version, followed by one tagged
/// value. Integers and floating-point bit patterns use network byte order,
/// lengths use unsigned base-128 varints, and object keys are written in sorted
/// UTF-8 order for deterministic output.
public enum KtenBinaryCodec {
  private static let magic: [UInt8] = [0x4b, 0x54, 0x45, 0x4e]
  private static let version: UInt8 = 1
  private static let maximumDepth = 512

  /// Converts a typed value tree to a deterministic binary document.
  ///
  /// - Parameter value: The root value to encode.
  /// - Returns: A versioned binary document.
  /// - Throws: `KtenError.nestingLimitExceeded` when the tree is too deep.
  public static func encode(_ value: KtenValue) throws -> Data {
    var bytes = magic
    bytes.append(version)
    try append(value, to: &bytes)
    return Data(bytes)
  }

  /// Decodes one complete binary document into its typed value tree.
  ///
  /// - Parameter data: A complete Kten binary document.
  /// - Returns: The decoded root value.
  /// - Throws: `KtenError` for an invalid header, malformed payload, or trailing bytes.
  public static func decode(_ data: Data) throws -> KtenValue {
    var reader = Reader(bytes: Array(data))
    guard try reader.read(count: magic.count) == magic else { throw KtenError.invalidHeader }
    let value = try reader.readByte()
    guard value == 1 else { throw KtenError.unsupportedVersion(value) }
    let result = try reader.readValue()
    guard reader.isAtEnd else { throw KtenError.trailingBytes }
    return result
  }

  /// One piece of the tree still to write: a value at a depth, or the member
  /// name that precedes an object's value.
  private enum PendingWrite {
    case value(KtenValue, depth: Int)
    case key(String)
  }

  /// Writes the tree in preorder through an explicit work stack rather than
  /// recursion: the depth limit has to reject deep trees itself, not delegate
  /// the answer to however much call stack the calling thread happens to have.
  private static func append(_ value: KtenValue, to bytes: inout [UInt8]) throws {
    var pending: [PendingWrite] = [.value(value, depth: 0)]
    while let write = pending.popLast() {
      switch write {
      case .key(let key):
        let encodedKey = Array(key.utf8)
        appendLength(encodedKey.count, to: &bytes)
        bytes.append(contentsOf: encodedKey)
      case .value(let value, let depth):
        guard depth <= maximumDepth else { throw KtenError.nestingLimitExceeded }
        switch value {
        case .null:
          bytes.append(0)
        case .bool(false):
          bytes.append(1)
        case .bool(true):
          bytes.append(2)
        case .signed(let number):
          bytes.append(3)
          append(UInt64(bitPattern: number), to: &bytes)
        case .unsigned(let number):
          bytes.append(4)
          append(number, to: &bytes)
        case .floating(let number):
          bytes.append(5)
          append(number.bitPattern, to: &bytes)
        case .string(let string):
          bytes.append(6)
          let value = Array(string.utf8)
          appendLength(value.count, to: &bytes)
          bytes.append(contentsOf: value)
        case .bytes(let value):
          bytes.append(7)
          appendLength(value.count, to: &bytes)
          bytes.append(contentsOf: value)
        case .array(let values):
          bytes.append(8)
          appendLength(values.count, to: &bytes)
          // The stack pops in reverse, so members enter it backwards.
          for value in values.reversed() { pending.append(.value(value, depth: depth + 1)) }
        case .object(let fields):
          bytes.append(9)
          let keys = fields.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
          appendLength(keys.count, to: &bytes)
          for key in keys.reversed() {
            if let field = fields[key] { pending.append(.value(field, depth: depth + 1)) }
            pending.append(.key(key))
          }
        }
      }
    }
  }

  /// Writes a length as an unsigned base-128 varint, low group first, as `readLength` reads it.
  private static func appendLength(_ length: Int, to bytes: inout [UInt8]) {
    var value = UInt64(length)
    while value >= 0x80 {
      bytes.append(UInt8(truncatingIfNeeded: value) | 0x80)
      value >>= 7
    }
    bytes.append(UInt8(value))
  }

  private static func append(_ value: UInt64, to bytes: inout [UInt8]) {
    for shift in stride(from: 56, through: 0, by: -8) {
      bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
    }
  }

  private struct Reader {
    let bytes: [UInt8]
    var offset = 0

    var isAtEnd: Bool { offset == bytes.count }

    mutating func readByte() throws -> UInt8 {
      guard offset < bytes.count else { throw KtenError.truncatedInput }
      defer { offset += 1 }
      return bytes[offset]
    }

    mutating func read(count: Int) throws -> [UInt8] {
      guard count >= 0, count <= bytes.count - offset else { throw KtenError.truncatedInput }
      defer { offset += count }
      return Array(bytes[offset..<(offset + count)])
    }

    mutating func readUInt64() throws -> UInt64 {
      let value = try read(count: 8)
      return value.reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
    }

    mutating func readLength() throws -> Int {
      var value: UInt64 = 0
      var shift: UInt64 = 0
      for index in 0..<10 {
        let byte = try readByte()
        let bits = UInt64(byte & 0x7f)
        guard shift < 64, bits <= (UInt64.max >> shift) else { throw KtenError.invalidLength }
        value |= bits << shift
        if byte & 0x80 == 0 {
          guard value <= UInt64(Int.max) else { throw KtenError.invalidLength }
          // An encoder writes a length in as few groups as it takes, so a
          // varint whose last group is zero is a longer spelling of a value
          // a shorter one already encodes: not a canonical document.
          if index > 0, bits == 0 { throw KtenError.nonCanonicalEncoding }
          return Int(value)
        }
        shift += 7
      }
      throw KtenError.invalidLength
    }

    mutating func readString() throws -> String {
      let count = try readLength()
      guard let string = String(bytes: try read(count: count), encoding: .utf8) else {
        throw KtenError.invalidUTF8
      }
      return string
    }

    /// A container whose members are still being read. `remaining` counts the
    /// members the document has not yet delivered, key and value each counting
    /// one object member once read together. The members read so far are not
    /// held here but on ``readValue()``'s own stacks of arrays and objects,
    /// one per open container of that kind, where each is grown in place: a
    /// collection carried in an enum payload is copied whole on every member
    /// added, which made a document of n members cost n² to read.
    private enum PartialContainer {
      /// An array collecting its elements in order.
      case array(remaining: Int)
      /// An object waiting for the next member name; `lastKey` is the name of
      /// the member just completed, for the sorted-order check.
      case objectKey(remaining: Int, lastKey: String?)
      /// An object whose member name was read, waiting for its value.
      case objectValue(remaining: Int, key: String)
    }

    /// Reads one complete value, iterating over an explicit stack of partial
    /// containers rather than recursing: the nesting limit has to reject deep
    /// documents itself, not delegate the answer to however much call stack
    /// the calling thread happens to have. A document's depth is the number of
    /// containers enclosing the value being read, which the stack counts.
    mutating func readValue() throws -> KtenValue {
      var containers: [PartialContainer] = []
      // The members of the open arrays and objects, innermost last.
      var arrays: [[KtenValue]] = []
      var objects: [[String: KtenValue]] = []
      var completed: KtenValue?
      while true {
        if completed == nil {
          // An object expecting a member name reads it before the value.
          if case .objectKey(let remaining, let lastKey) = containers.last {
            let key = try readString()
            // An encoder writes member names in sorted UTF-8 order. Names that
            // repeat or step backwards are not an encoding one produces, so the
            // document is not the canonical encoding of the object it holds.
            if let last = lastKey {
              if key == last { throw KtenError.duplicateKey(key) }
              if key.utf8.lexicographicallyPrecedes(last.utf8) { throw KtenError.nonCanonicalEncoding }
            }
            containers[containers.count - 1] = .objectValue(remaining: remaining, key: key)
          }
          // The value about to be read sits inside every open container.
          guard containers.count <= KtenBinaryCodec.maximumDepth else { throw KtenError.nestingLimitExceeded }
          let tag = try readByte()
          switch tag {
          case 0: completed = .null
          case 1: completed = .bool(false)
          case 2: completed = .bool(true)
          case 3: completed = .signed(Int64(bitPattern: try readUInt64()))
          case 4: completed = .unsigned(try readUInt64())
          case 5: completed = .floating(Double(bitPattern: try readUInt64()))
          case 6: completed = .string(try readString())
          case 7: completed = .bytes(try read(count: readLength()))
          case 8:
            let count = try readLength()
            guard count <= bytes.count - offset else { throw KtenError.invalidLength }
            if count == 0 {
              completed = .array([])
            } else {
              var values: [KtenValue] = []
              values.reserveCapacity(count)
              arrays.append(values)
              containers.append(.array(remaining: count))
            }
          case 9:
            let count = try readLength()
            guard count <= bytes.count - offset else { throw KtenError.invalidLength }
            if count == 0 {
              completed = .object([:])
            } else {
              var fields: [String: KtenValue] = [:]
              fields.reserveCapacity(count)
              objects.append(fields)
              containers.append(.objectKey(remaining: count, lastKey: nil))
            }
          default:
            throw KtenError.invalidTag(tag)
          }
        }
        if let value = completed {
          guard let frame = containers.last else { return value }
          completed = nil
          switch frame {
          case .array(let remaining):
            arrays[arrays.count - 1].append(value)
            if remaining == 1 {
              containers.removeLast()
              completed = .array(arrays.removeLast())
            } else {
              containers[containers.count - 1] = .array(remaining: remaining - 1)
            }
          case .objectValue(let remaining, let key):
            objects[objects.count - 1][key] = value
            if remaining == 1 {
              containers.removeLast()
              completed = .object(objects.removeLast())
            } else {
              containers[containers.count - 1] = .objectKey(remaining: remaining - 1, lastKey: key)
            }
          case .objectKey:
            // A value never completes while its object still waits for the
            // member name: reading the name moves the frame to objectValue in
            // the same pass, before the value is read.
            fatalError("kten internal error: object key frame delivered a value")
          }
        }
      }
    }
  }
}
