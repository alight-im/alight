import XPC

/// Code-signature validation categories meaningful in a lightweight code
/// requirement. Categories 7…9 name restricted system-generated binaries and
/// are deliberately not representable here.
public enum HostedPeerValidationCategory: Int64, Sendable, CaseIterable {
  case operatingSystem = 1
  case testFlight = 2
  case development = 3
  case appStore = 4
  case enterprise = 5
  case developerID = 6
  case otherSigned = 10

  /// The distribution methods accepted by Apple's team-identity peer
  /// requirement on macOS: development, TestFlight, App Store and Developer
  /// ID. Use an explicit list when a service intentionally accepts another
  /// category.
  public static var appleIssuedDistribution: [Self] {
    [.testFlight, .development, .appStore, .developerID]
  }
}

/// The type checked by operation 11 of a lightweight-code-requirement
/// entitlement query.
public enum HostedPeerEntitlementValueType: Int64, Sendable {
  case dictionary = 1
  case array = 2
  case integer = 3
  case string = 4
  case boolean = 5
}

/// One virtual-machine step of an entitlement query. The cases use the exact
/// operation codes documented for lightweight code requirements; the type
/// preserves that contract instead of collapsing distinct string operations.
public enum HostedPeerEntitlementStep: Sendable {
  case selectKey(String)
  case selectIndex(Int64)
  case matchString(String)
  case matchStringPrefix(String)
  case matchBool(Bool)
  case stringValueAllowed(String)
  case matchInteger(Int64)
  case stringPrefixValueAllowed(String)
  case selectKeyWithPrefix(String)
  case integerValueAllowed(Int64)
  case matchType(HostedPeerEntitlementValueType)

  var code: Int64 {
    switch self {
    case .selectKey: return 1
    case .selectIndex: return 2
    case .matchString: return 3
    case .matchStringPrefix: return 4
    case .matchBool: return 5
    case .stringValueAllowed: return 6
    case .matchInteger: return 7
    case .stringPrefixValueAllowed: return 8
    case .selectKeyWithPrefix: return 9
    case .integerValueAllowed: return 10
    case .matchType: return 11
    }
  }
}

/// A typed entitlement query for a lightweight code requirement. Construct
/// the common exact requirements with `exists`, `bool`, `string`, `stringAllowed`,
/// `integer` or `integerAllowed`; raw steps remain available for nested
/// entitlement dictionaries and arrays.
public struct HostedPeerEntitlementQuery: Sendable {
  public let steps: [HostedPeerEntitlementStep]

  public init?(steps: [HostedPeerEntitlementStep]) {
    guard !steps.isEmpty, steps.allSatisfy({ Self.valid(step: $0) }) else { return nil }
    self.steps = steps
  }

  public static func exists(_ key: String) -> Self? {
    Self(steps: [.selectKey(key)])
  }

  public static func bool(_ key: String, is value: Bool) -> Self? {
    Self(steps: [.selectKey(key), .matchBool(value)])
  }

  /// Require a scalar string entitlement exactly. For entitlements that may
  /// be either a scalar or a list member use `stringAllowed`.
  public static func string(_ key: String, is value: String) -> Self? {
    Self(steps: [.selectKey(key), .matchString(value)])
  }

  /// Require a string entitlement value that is either exactly `value` or a
  /// list containing `value`, matching the LWCR string-value-allowed operation.
  public static func stringAllowed(_ key: String, value: String) -> Self? {
    Self(steps: [.selectKey(key), .stringValueAllowed(value)])
  }

  public static func integer(_ key: String, is value: Int64) -> Self? {
    Self(steps: [.selectKey(key), .matchInteger(value)])
  }

  /// Require an integer entitlement value that is either exactly `value` or a
  /// list containing `value`.
  public static func integerAllowed(_ key: String, value: Int64) -> Self? {
    Self(steps: [.selectKey(key), .integerValueAllowed(value)])
  }

  private static func valid(step: HostedPeerEntitlementStep) -> Bool {
    switch step {
    case .selectKey(let key), .matchString(let key), .matchStringPrefix(let key),
      .stringValueAllowed(let key), .stringPrefixValueAllowed(let key), .selectKeyWithPrefix(let key):
      return validString(key)
    case .selectIndex(let index):
      return index >= 0
    case .matchBool, .matchInteger, .integerValueAllowed, .matchType:
      return true
    }
  }
}

/// One fact in a lightweight code requirement. Collection cases encode the
/// documented `$in` form. CD hashes are variable-length because a universal or
/// future signature may use a different digest; empty hashes are invalid.
public enum HostedPeerCodeFact: Sendable {
  case signingIdentifier(String)
  case signingIdentifierAny([String])
  case teamIdentifier(String)
  case teamIdentifierAny([String])
  case validationCategory(HostedPeerValidationCategory)
  case validationCategoryAny([HostedPeerValidationCategory])
  case cdhash([UInt8])
  case cdhashAny([[UInt8]])
  case entitlement(HostedPeerEntitlementQuery)
  case onSystemVolume(Bool)
  case onAuthorizedAuthAPFSVolume(Bool)
  case isSIPProtected(Bool)
  case isInitProcess(Bool)
}

/// A boolean expression over lightweight-code-requirement facts. `and` and
/// `or` use the array operator forms so repeated facts and repeated operators
/// remain representable rather than being lost through XPC dictionary keys.
public indirect enum HostedPeerCodeExpression: Sendable {
  case fact(HostedPeerCodeFact)
  case and([HostedPeerCodeExpression])
  case or([HostedPeerCodeExpression])
  case optional(HostedPeerCodeExpression)
}

/// A peer code-signing requirement for one already created XPC connection.
/// The lightweight form is encoded freshly for every application, so no mutable
/// XPC object escapes this value. Application is fail-closed: a nonzero XPC
/// status is false and the caller must not use the connection as authenticated.
public struct HostedXPCPeerRequirement: Sendable {
  private enum Backing: Sendable {
    case sameTeamIdentity(signingIdentifier: String?)
    case platformIdentity(signingIdentifier: String?)
    case lightweight(HostedPeerCodeExpression)
  }

  private let backing: Backing

  /// Require the peer to be signed with the same team identifier as this
  /// process, optionally with one exact signing identifier. This uses XPC's
  /// native team-identity requirement rather than approximating it in an LWCR.
  public init?(sameTeamSigningIdentifier signingIdentifier: String? = nil) {
    guard validOptionalString(signingIdentifier) else { return nil }
    backing = .sameTeamIdentity(signingIdentifier: signingIdentifier)
  }

  /// Require an Apple platform binary, optionally with one exact signing
  /// identifier. Hosted Tarwin device peers normally need a team or explicit
  /// lightweight requirement instead; this case exists for operating-system
  /// mediators only.
  public init?(platformSigningIdentifier signingIdentifier: String? = nil) {
    guard validOptionalString(signingIdentifier) else { return nil }
    backing = .platformIdentity(signingIdentifier: signingIdentifier)
  }

  /// Require a validated lightweight code requirement expression.
  public init?(lightweight expression: HostedPeerCodeExpression) {
    guard Self.valid(expression) else { return nil }
    backing = .lightweight(expression)
  }

  /// Build the common explicit-team requirement. When several validation
  /// categories are supplied they encode as one `$in` category fact, not as
  /// alternative expressions whose other requirements could differ.
  public init?(
    teamIdentifier: String,
    signingIdentifier: String? = nil,
    validationCategories: [HostedPeerValidationCategory] =
      HostedPeerValidationCategory.appleIssuedDistribution,
    entitlements: [HostedPeerEntitlementQuery] = []
  ) {
    // Omitting the category fact would silently admit every signing
    // validation category, including signatures outside Apple-issued
    // distribution. Require an explicit nonempty choice instead.
    guard !validationCategories.isEmpty else { return nil }
    var expressions: [HostedPeerCodeExpression] = [.fact(.teamIdentifier(teamIdentifier))]
    if let signingIdentifier {
      expressions.append(.fact(.signingIdentifier(signingIdentifier)))
    }
    if validationCategories.count == 1, let category = validationCategories.first {
      expressions.append(.fact(.validationCategory(category)))
    } else {
      expressions.append(.fact(.validationCategoryAny(validationCategories)))
    }
    for entitlement in entitlements {
      expressions.append(.fact(.entitlement(entitlement)))
    }
    let root: HostedPeerCodeExpression = expressions.count == 1 ? expressions[0] : .and(expressions)
    self.init(lightweight: root)
  }

  /// Install the requirement on an inactive connection. XPC permits only one
  /// peer requirement on a connection; false is exact failure evidence and the
  /// connection must not be treated as authenticated.
  @discardableResult
  public func apply(to connection: xpc_connection_t) -> Bool {
    switch backing {
    case .sameTeamIdentity(let signingIdentifier):
      if let signingIdentifier {
        return signingIdentifier.withCString {
          xpc_connection_set_peer_team_identity_requirement(connection, $0) == 0
        }
      }
      return xpc_connection_set_peer_team_identity_requirement(connection, nil) == 0
    case .platformIdentity(let signingIdentifier):
      if let signingIdentifier {
        return signingIdentifier.withCString {
          xpc_connection_set_peer_platform_identity_requirement(connection, $0) == 0
        }
      }
      return xpc_connection_set_peer_platform_identity_requirement(connection, nil) == 0
    case .lightweight(let expression):
      guard let object = Self.encode(expression) else { return false }
      return xpc_connection_set_peer_lightweight_code_requirement(connection, object) == 0
    }
  }

  /// Encode the validated expression as a fresh LWCR dictionary. The object
  /// is the exact constraint passed to XPC by `apply`; exposing it also lets
  /// hosts and tests inspect the precise authentication contract without
  /// mutating shared requirement state.
  public func makeLightweightCodeRequirementObject() -> xpc_object_t? {
    guard case .lightweight(let expression) = backing else { return nil }
    return Self.encode(expression)
  }

  private static func valid(_ expression: HostedPeerCodeExpression) -> Bool {
    switch expression {
    case .fact(let fact):
      return valid(fact)
    case .and(let children), .or(let children):
      return !children.isEmpty && children.allSatisfy { valid($0) }
    case .optional(let child):
      return valid(child)
    }
  }

  private static func valid(_ fact: HostedPeerCodeFact) -> Bool {
    switch fact {
    case .signingIdentifier(let value), .teamIdentifier(let value):
      return validString(value)
    case .signingIdentifierAny(let values), .teamIdentifierAny(let values):
      return !values.isEmpty && values.allSatisfy { validString($0) }
    case .validationCategory:
      return true
    case .validationCategoryAny(let values):
      return !values.isEmpty
    case .cdhash(let value):
      return !value.isEmpty
    case .cdhashAny(let values):
      return !values.isEmpty && values.allSatisfy { !$0.isEmpty }
    case .entitlement:
      return true
    case .onSystemVolume, .onAuthorizedAuthAPFSVolume, .isSIPProtected, .isInitProcess:
      return true
    }
  }

  private static func encode(_ expression: HostedPeerCodeExpression) -> xpc_object_t? {
    switch expression {
    case .fact(let fact):
      let dictionary = xpc_dictionary_create(nil, nil, 0)
      encode(fact, into: dictionary)
      return dictionary
    case .and(let children):
      return encodeArrayOperator("$and-array", children: children)
    case .or(let children):
      return encodeArrayOperator("$or-array", children: children)
    case .optional(let child):
      guard let value = encode(child) else { return nil }
      let dictionary = xpc_dictionary_create(nil, nil, 0)
      xpc_dictionary_set_value(dictionary, "$optional", value)
      return dictionary
    }
  }

  /// Encode the documented array operator. Every element is a two-entry
  /// array whose first entry names the nested expression's top-level implicit
  /// conjunction and whose second entry is that expression's dictionary.
  private static func encodeArrayOperator(
    _ key: String, children: [HostedPeerCodeExpression]
  ) -> xpc_object_t? {
    guard !children.isEmpty else { return nil }
    let expressions = xpc_array_create(nil, 0)
    for child in children {
      guard let childObject = encode(child) else { return nil }
      let entry = xpc_array_create(nil, 0)
      xpc_array_append_value(entry, xpc_string_create("$and"))
      xpc_array_append_value(entry, childObject)
      xpc_array_append_value(expressions, entry)
    }
    let dictionary = xpc_dictionary_create(nil, nil, 0)
    key.withCString { xpc_dictionary_set_value(dictionary, $0, expressions) }
    return dictionary
  }

  private static func encode(_ fact: HostedPeerCodeFact, into dictionary: xpc_object_t) {
    switch fact {
    case .signingIdentifier(let value):
      setString(value, for: "signing-identifier", in: dictionary)
    case .signingIdentifierAny(let values):
      setStringSet(values, for: "signing-identifier", in: dictionary)
    case .teamIdentifier(let value):
      setString(value, for: "team-identifier", in: dictionary)
    case .teamIdentifierAny(let values):
      setStringSet(values, for: "team-identifier", in: dictionary)
    case .validationCategory(let value):
      xpc_dictionary_set_int64(dictionary, "validation-category", value.rawValue)
    case .validationCategoryAny(let values):
      let list = xpc_array_create(nil, 0)
      for value in values { xpc_array_append_value(list, xpc_int64_create(value.rawValue)) }
      setIn(list, for: "validation-category", in: dictionary)
    case .cdhash(let value):
      setData(value, for: "cdhash", in: dictionary)
    case .cdhashAny(let values):
      let list = xpc_array_create(nil, 0)
      for value in values {
        value.withUnsafeBytes { bytes in
          xpc_array_append_value(list, xpc_data_create(bytes.baseAddress, bytes.count))
        }
      }
      setIn(list, for: "cdhash", in: dictionary)
    case .entitlement(let query):
      let entitlement = xpc_dictionary_create(nil, nil, 0)
      let steps = xpc_array_create(nil, 0)
      for step in query.steps {
        let operation = xpc_array_create(nil, 0)
        xpc_array_append_value(operation, xpc_int64_create(step.code))
        appendEntitlementParameter(step, to: operation)
        xpc_array_append_value(steps, operation)
      }
      xpc_dictionary_set_value(entitlement, "$query", steps)
      xpc_dictionary_set_value(dictionary, "entitlements", entitlement)
    case .onSystemVolume(let value):
      xpc_dictionary_set_bool(dictionary, "on-system-volume", value)
    case .onAuthorizedAuthAPFSVolume(let value):
      xpc_dictionary_set_bool(dictionary, "on-authorized-authapfs-volume", value)
    case .isSIPProtected(let value):
      xpc_dictionary_set_bool(dictionary, "is-sip-protected", value)
    case .isInitProcess(let value):
      xpc_dictionary_set_bool(dictionary, "is-init-proc", value)
    }
  }

  private static func appendEntitlementParameter(
    _ step: HostedPeerEntitlementStep, to operation: xpc_object_t
  ) {
    switch step {
    case .selectKey(let value), .matchString(let value), .matchStringPrefix(let value),
      .stringValueAllowed(let value), .stringPrefixValueAllowed(let value),
      .selectKeyWithPrefix(let value):
      xpc_array_append_value(operation, xpc_string_create(value))
    case .selectIndex(let value), .matchInteger(let value), .integerValueAllowed(let value):
      xpc_array_append_value(operation, xpc_int64_create(value))
    case .matchBool(let value):
      xpc_array_append_value(operation, xpc_bool_create(value))
    case .matchType(let value):
      xpc_array_append_value(operation, xpc_int64_create(value.rawValue))
    }
  }

  private static func setString(_ value: String, for key: String, in dictionary: xpc_object_t) {
    value.withCString { xpc_dictionary_set_string(dictionary, key, $0) }
  }

  private static func setStringSet(_ values: [String], for key: String, in dictionary: xpc_object_t) {
    let list = xpc_array_create(nil, 0)
    for value in values { xpc_array_append_value(list, xpc_string_create(value)) }
    setIn(list, for: key, in: dictionary)
  }

  private static func setIn(_ list: xpc_object_t, for key: String, in dictionary: xpc_object_t) {
    let operation = xpc_dictionary_create(nil, nil, 0)
    xpc_dictionary_set_value(operation, "$in", list)
    xpc_dictionary_set_value(dictionary, key, operation)
  }

  private static func setData(_ value: [UInt8], for key: String, in dictionary: xpc_object_t) {
    value.withUnsafeBytes { bytes in
      xpc_dictionary_set_data(dictionary, key, bytes.baseAddress, bytes.count)
    }
  }
}

private func validOptionalString(_ value: String?) -> Bool {
  guard let value else { return true }
  return validString(value)
}

private func validString(_ value: String) -> Bool {
  !value.isEmpty && !value.contains("\0")
}
