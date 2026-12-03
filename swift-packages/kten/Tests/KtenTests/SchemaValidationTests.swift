import Foundation
import Testing

import Kten

@Suite("Kten schema validation")
struct SchemaValidationTests {
  /// Runs validation and returns its typed failure, making the exact case and
  /// path part of the behavioural assertion rather than an error-message test.
  private func issue(in schema: KtenSchema, value: KtenValue) -> KtenSchemaValidationError? {
    do {
      try schema.validate(value)
      return nil
    } catch let error as KtenSchemaValidationError {
      return error
    } catch {
      Issue.record("schema validation threw a non-schema error: \(error)")
      return nil
    }
  }

  @Test func scalarSchemasAcceptTheirValueKinds() {
    #expect(
      KtenSchema.null.accepts(.null)
        && KtenSchema.boolean.accepts(.bool(false))
        && KtenSchema.integer.accepts(.signed(-2))
        && KtenSchema.integer.accepts(.unsigned(2))
        && KtenSchema.number.accepts(.signed(-2))
        && KtenSchema.number.accepts(.unsigned(2))
        && KtenSchema.number.accepts(.floating(2.5))
        && KtenSchema.string.accepts(.string("text"))
        && KtenSchema.bytes.accepts(.bytes([1, 2])))
  }

  @Test func scalarSchemasRejectOtherStructuralKinds() {
    #expect(
      !KtenSchema.null.accepts(.bool(false))
        && !KtenSchema.boolean.accepts(.signed(1))
        && !KtenSchema.integer.accepts(.floating(1))
        && !KtenSchema.number.accepts(.string("1"))
        && !KtenSchema.string.accepts(.bytes([49]))
        && !KtenSchema.bytes.accepts(.string("1")))
  }

  @Test func objectFieldsArraysAndNestedValuesValidate() {
    let schema = KtenSchema.object(fields: [
      KtenField("name", schema: .string),
      KtenField("build", schema: .integer),
      KtenField("tags", schema: .array(.string), required: false),
    ])
    let value = KtenValue.object([
      "name": .string("package"),
      "build": .unsigned(412),
      "tags": .array([.string("boot"), .string("packaging")]),
    ])
    #expect(schema.accepts(value))
  }

  @Test func aMissingRequiredFieldIsReportedAtTheObject() {
    let schema = KtenSchema.object(fields: [
      KtenField("name", schema: .string),
      KtenField("build", schema: .integer),
    ])
    #expect(issue(in: schema, value: .object(["name": .string("package")]))
      == .missingField(path: [], field: "build"))
  }

  @Test func anOptionalFieldMayBeAbsentButNullStillFollowsItsSchema() {
    let schema = KtenSchema.object(fields: [
      KtenField("name", schema: .string),
      KtenField("comment", schema: .string, required: false),
    ])
    #expect(
      schema.accepts(.object(["name": .string("package")]))
        && !schema.accepts(.object(["name": .string("package"), "comment": .null])))
  }

  @Test func optionalSchemaAdmitsNullWithoutMakingTheFieldAbsent() {
    let schema = KtenSchema.object(fields: [
      KtenField("comment", schema: .optional(.string)),
    ])
    #expect(
      schema.accepts(.object(["comment": .null]))
        && schema.accepts(.object(["comment": .string("ready")]))
        && !schema.accepts(.object([:])))
  }

  @Test func nullSchemaDescribesAnExplicitNullSentinel() {
    let schema = KtenSchema.object(fields: [KtenField("checksum", schema: .null)])
    #expect(
      schema.accepts(.object(["checksum": .null]))
        && !schema.accepts(.object(["checksum": .string("none")]))
        && !schema.accepts(.object([:])))
  }

  @Test func unknownFieldsFollowTheObjectPolicy() {
    let fields = [KtenField("name", schema: .string)]
    let value = KtenValue.object(["name": .string("package"), "extra": .bool(true)])
    #expect(
      !KtenSchema.object(fields: fields).accepts(value)
        && KtenSchema.object(fields: fields, allowsAdditionalFields: true).accepts(value))
  }

  @Test func enumerationAcceptsOnlyItsFixedStrings() {
    let schema = KtenSchema.enumeration(["boot", "packaging"])
    #expect(
      schema.accepts(.string("boot"))
        && !schema.accepts(.string("ci"))
        && !schema.accepts(.bytes([1])))
  }

  @Test func aNestedMismatchCarriesItsTypedArrayAndFieldPath() {
    let schema = KtenSchema.array(.object(fields: [KtenField("name", schema: .string)]))
    let value = KtenValue.array([
      .object(["name": .string("first")]),
      .object(["name": .signed(2)]),
    ])
    #expect(issue(in: schema, value: value)
      == .typeMismatch(path: [.index(1), .field("name")], expected: "string", actual: "integer"))
  }

  @Test func validationIsDeterministicForAMissingAndUnexpectedObject() {
    let schema = KtenSchema.object(fields: [
      KtenField("name", schema: .string),
      KtenField("build", schema: .integer),
    ])
    let value = KtenValue.object(["name": .string("package"), "extra": .bool(true)])
    #expect(issue(in: schema, value: value) == .missingField(path: [], field: "build"))
  }

  @Test func duplicateSchemaFieldsAreRejectedBeforeTheValueIsRead() {
    let schema = KtenSchema.object(fields: [
      KtenField("name", schema: .string),
      KtenField("name", schema: .integer),
    ])
    let issue = issue(in: schema, value: .object(["name": .string("package")]))
    var rejectedDuplicateAtSchemaRoot = false
    if case .duplicateSchemaField(let path, let field)? = issue {
      rejectedDuplicateAtSchemaRoot = path.isEmpty && field == "name"
    }
    #expect(rejectedDuplicateAtSchemaRoot)
  }

  @Test func schemaBeyondTheDepthLimitIsRejectedWithoutCallStackRecursion() {
    var schema = KtenSchema.null
    for _ in 0..<600 {
      schema = .array(schema)
    }
    let issue = issue(in: schema, value: .null)
    var rejectedForSchemaDepth = false
    if case .schemaNestingLimitExceeded? = issue {
      rejectedForSchemaDepth = true
    }
    #expect(rejectedForSchemaDepth)
  }

  @Test func wideArrayValidationStaysLinearAtScale() {
    let elements = (0..<100_000).map { KtenValue.signed(Int64($0)) }
    let start = ContinuousClock.now
    let valid = KtenSchema.array(.integer).accepts(.array(elements))
    let elapsed = ContinuousClock.now - start
    #expect(valid && elapsed < .seconds(2))
  }
}
