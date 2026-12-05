/// A named member in an object schema.
public struct KtenField: Sendable, Equatable {
  /// The member's stable name.
  public var name: String

  /// The member's value schema.
  public var schema: KtenSchema

  /// Whether the member must be present in an encoded object.
  public var isRequired: Bool

  /// Creates one named field declaration.
  public init(_ name: String, schema: KtenSchema, required: Bool = true) {
    self.name = name
    self.schema = schema
    self.isRequired = required
  }
}

/// A typed description of values accepted by a Codable model or tool.
///
/// Schemas are ordinary Swift values, so a caller can validate data locally or
/// translate a schema at a boundary that requires another representation. The
/// Kten package itself does not depend on JSON Schema or a provider SDK.
public indirect enum KtenSchema: Sendable, Equatable {
  /// An explicit absence of a value.
  case null

  /// A Boolean value.
  case boolean

  /// A signed or unsigned integer value.
  case integer

  /// A numeric value that may be integral or floating point.
  case number

  /// A UTF-8 string.
  case string

  /// An opaque byte sequence.
  case bytes

  /// An ordered sequence whose elements match the associated schema.
  case array(KtenSchema)

  /// An object with named fields and an explicit unknown-field policy.
  case object(fields: [KtenField], allowsAdditionalFields: Bool = false)

  /// A value restricted to a fixed list of strings.
  case enumeration([String])

  /// An optional value represented by either the wrapped type or `null`.
  case optional(KtenSchema)

  /// Whether `value` conforms to this schema.
  ///
  /// This is the non-throwing form of `validate(_:)`, for probes that only
  /// need a verdict. Use `validate(_:)` when the caller needs the typed
  /// mismatch and its path.
  public func accepts(_ value: KtenValue) -> Bool {
    KtenSchemaValidator.issue(in: self, value: value) == nil
  }

  /// Checks that `value` conforms to this schema.
  ///
  /// Validation is deterministic and fails at the first violation: required
  /// object fields are examined in declaration order, unexpected fields in
  /// canonical key order, arrays in element order and object values in schema
  /// declaration order. An object field is missing only when it is absent;
  /// an explicit `null` is then checked against the field's own schema, so
  /// `.optional` is what admits null. Validation also rejects ambiguous
  /// schemas, such as one object declaring the same field twice, before
  /// inspecting the value.
  ///
  /// - Throws: `KtenSchemaValidationError` describing the first violation.
  public func validate(_ value: KtenValue) throws {
    if let issue = KtenSchemaValidator.issue(in: self, value: value) {
      throw issue
    }
  }
}

/// One component in the path of a value rejected by schema validation.
public enum KtenSchemaPathComponent: Sendable, Equatable, CustomStringConvertible {
  /// A named object member.
  case field(String)

  /// An ordered array element.
  case index(Int)

  public var description: String {
    switch self {
    case .field(let name): "[\(String(reflecting: name))]"
    case .index(let index): "[\(index)]"
    }
  }
}

/// The first way a value or schema failed `KtenSchema.validate(_:)`.
public enum KtenSchemaValidationError: Error, Sendable, Equatable, CustomStringConvertible {
  /// One object schema declares the same field more than once.
  case duplicateSchemaField(path: [KtenSchemaPathComponent], field: String)

  /// The schema exceeds validation's depth limit.
  case schemaNestingLimitExceeded(path: [KtenSchemaPathComponent])

  /// A value's structural type does not match the schema.
  case typeMismatch(path: [KtenSchemaPathComponent], expected: String, actual: String)

  /// An object does not contain a required field.
  case missingField(path: [KtenSchemaPathComponent], field: String)

  /// An object contains a field its schema does not allow.
  case unexpectedField(path: [KtenSchemaPathComponent], field: String)

  /// A string is not one of an enumeration schema's fixed values.
  case enumerationMismatch(path: [KtenSchemaPathComponent], value: String)

  public var description: String {
    switch self {
    case .duplicateSchemaField(let path, let field):
      "invalid Kten schema at \(Self.render(path)): duplicate field \(field)"
    case .schemaNestingLimitExceeded(let path):
      "invalid Kten schema at \(Self.render(path)): schema nesting exceeds the validation limit"
    case .typeMismatch(let path, let expected, let actual):
      "Kten schema mismatch at \(Self.render(path)): expected \(expected), found \(actual)"
    case .missingField(let path, let field):
      "Kten schema mismatch at \(Self.render(path)): missing field \(field)"
    case .unexpectedField(let path, let field):
      "Kten schema mismatch at \(Self.render(path)): unexpected field \(field)"
    case .enumerationMismatch(let path, let value):
      "Kten schema mismatch at \(Self.render(path)): \(value) is not in the enumeration"
    }
  }

  /// Renders a typed path for a person reading the error. The typed path in
  /// the error remains the machine-readable form.
  private static func render(_ path: [KtenSchemaPathComponent]) -> String {
    "$" + path.map(\.description).joined()
  }
}

/// Schema validation. The schema shape walk is iterative because a
/// programmatically built schema can be arbitrarily deep before it is rejected;
/// value recursion then runs only inside that bounded schema depth.
private enum KtenSchemaValidator {
  static let maximumDepth = 512

  private struct SchemaJob {
    var schema: KtenSchema
    var path: [KtenSchemaPathComponent]
    var depth: Int
  }

  static func issue(in schema: KtenSchema, value: KtenValue) -> KtenSchemaValidationError? {
    if let issue = schemaIssue(in: schema) { return issue }
    var path: [KtenSchemaPathComponent] = []
    return valueIssue(in: schema, value: value, path: &path)
  }

  /// Validates one value. The schema walk above has already bounded schema
  /// depth, which also bounds this recursion: no value branch can descend
  /// through more arrays, objects or optional wrappers than the schema carries.
  private static func valueIssue(
    in schema: KtenSchema,
    value: KtenValue,
    path: inout [KtenSchemaPathComponent]
  ) -> KtenSchemaValidationError? {
    switch schema {
    case .null:
      guard case .null = value else {
        return mismatch(value, path: path, expected: "null")
      }
    case .boolean:
      guard case .bool = value else {
        return mismatch(value, path: path, expected: "Boolean")
      }
    case .integer:
      switch value {
      case .signed, .unsigned: break
      default: return mismatch(value, path: path, expected: "integer")
      }
    case .number:
      switch value {
      case .signed, .unsigned, .floating: break
      default: return mismatch(value, path: path, expected: "number")
      }
    case .string:
      guard case .string = value else {
        return mismatch(value, path: path, expected: "string")
      }
    case .bytes:
      guard case .bytes = value else {
        return mismatch(value, path: path, expected: "bytes")
      }
    case .enumeration(let choices):
      guard case .string(let text) = value else {
        return mismatch(value, path: path, expected: "string")
      }
      guard choices.contains(text) else {
        return .enumerationMismatch(path: path, value: text)
      }
    case .array(let elementSchema):
      guard case .array(let elements) = value else {
        return mismatch(value, path: path, expected: "array")
      }
      for (index, element) in elements.enumerated() {
        path.append(.index(index))
        let issue = valueIssue(in: elementSchema, value: element, path: &path)
        path.removeLast()
        if let issue { return issue }
      }
    case .object(let fields, let allowsAdditionalFields):
      guard case .object(let members) = value else {
        return mismatch(value, path: path, expected: "object")
      }
      for field in fields where field.isRequired {
        if members[field.name] == nil {
          return .missingField(path: path, field: field.name)
        }
      }
      if !allowsAdditionalFields {
        let declared = Set(fields.map(\.name))
        for name in members.keys.sorted(by: canonicalOrder) where !declared.contains(name) {
          return .unexpectedField(path: path, field: name)
        }
      }
      for field in fields {
        guard let member = members[field.name] else { continue }
        path.append(.field(field.name))
        let issue = valueIssue(in: field.schema, value: member, path: &path)
        path.removeLast()
        if let issue { return issue }
      }
    case .optional(let wrapped):
      if case .null = value { break }
      return valueIssue(in: wrapped, value: value, path: &path)
    }
    return nil
  }

  /// Validates the schema itself before a value is inspected. Duplicate names
  /// in one object would make validation depend on declaration order, so they
  /// are schema errors rather than value mismatches.
  private static func schemaIssue(in schema: KtenSchema) -> KtenSchemaValidationError? {
    var pending = [SchemaJob(schema: schema, path: [], depth: 0)]
    while let job = pending.popLast() {
      guard job.depth <= maximumDepth else {
        return .schemaNestingLimitExceeded(path: job.path)
      }
      switch job.schema {
      case .array(let element), .optional(let element):
        pending.append(SchemaJob(schema: element, path: job.path, depth: job.depth + 1))
      case .object(let fields, _):
        var names: Set<String> = []
        for field in fields {
          guard names.insert(field.name).inserted else {
            return .duplicateSchemaField(path: job.path, field: field.name)
          }
        }
        for field in fields {
          pending.append(SchemaJob(
            schema: field.schema,
            path: job.path + [.field(field.name)],
            depth: job.depth + 1))
        }
      case .null, .boolean, .integer, .number, .string, .bytes, .enumeration:
        break
      }
    }
    return nil
  }

  private static func mismatch(
    _ value: KtenValue,
    path: [KtenSchemaPathComponent],
    expected: String
  ) -> KtenSchemaValidationError {
    .typeMismatch(path: path, expected: expected, actual: value.schemaTypeName)
  }

  private static func canonicalOrder(_ left: String, _ right: String) -> Bool {
    left.utf8.lexicographicallyPrecedes(right.utf8)
  }
}

private extension KtenValue {
  /// The schema vocabulary's name for this value's structural type.
  var schemaTypeName: String {
    switch self {
    case .null: "null"
    case .bool: "Boolean"
    case .signed, .unsigned: "integer"
    case .floating: "floating-point number"
    case .string: "string"
    case .bytes: "bytes"
    case .array: "array"
    case .object: "object"
    }
  }
}

/// Adds a reusable typed schema to a `Codable` model.
public protocol KtenSchemaProviding: Codable, Sendable {
  /// The schema corresponding to this model's encoded shape.
  static var ktenSchema: KtenSchema { get }
}
