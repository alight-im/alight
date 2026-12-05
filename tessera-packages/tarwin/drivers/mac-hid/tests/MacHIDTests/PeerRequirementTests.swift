import XCTest
import XPC
import HostedDeviceWire

final class PeerRequirementTests: XCTestCase {
  func testTeamRequirementEncodesCompleteLightweightConstraint() throws {
    let entitlement = try XCTUnwrap(
      HostedPeerEntitlementQuery.bool("com.apple.developer.device-access", is: true))
    let requirement = try XCTUnwrap(HostedXPCPeerRequirement(
      teamIdentifier: "8XCUU22SN2",
      signingIdentifier: "dev.tessera.tarwind",
      entitlements: [entitlement]))
    let object = try XCTUnwrap(requirement.makeLightweightCodeRequirementObject())
    XCTAssertEqual(xpc_get_type(object), XPC_TYPE_DICTIONARY)

    let expressions = try XCTUnwrap(xpc_dictionary_get_value(object, "$and-array"))
    XCTAssertEqual(xpc_get_type(expressions), XPC_TYPE_ARRAY)
    XCTAssertEqual(xpc_array_get_count(expressions), 4)

    var facts: [String: xpc_object_t] = [:]
    for index in 0..<xpc_array_get_count(expressions) {
      let entry = xpc_array_get_value(expressions, index)
      XCTAssertEqual(xpc_get_type(entry), XPC_TYPE_ARRAY)
      XCTAssertEqual(xpc_array_get_count(entry), 2)
      let operation = xpc_array_get_value(entry, 0)
      XCTAssertEqual(xpc_get_type(operation), XPC_TYPE_STRING)
      XCTAssertEqual(xpcString(operation), "$and")
      let factObject = xpc_array_get_value(entry, 1)
      XCTAssertEqual(xpc_get_type(factObject), XPC_TYPE_DICTIONARY)
      for key in ["team-identifier", "signing-identifier", "validation-category", "entitlements"] {
        if let value = xpc_dictionary_get_value(factObject, key) { facts[key] = value }
      }
    }

    let team = try XCTUnwrap(facts["team-identifier"])
    XCTAssertEqual(xpc_get_type(team), XPC_TYPE_STRING)
    XCTAssertEqual(xpcString(team), "8XCUU22SN2")
    let signing = try XCTUnwrap(facts["signing-identifier"])
    XCTAssertEqual(xpcString(signing), "dev.tessera.tarwind")

    let categoryOperation = try XCTUnwrap(facts["validation-category"])
    let categoryList = try XCTUnwrap(xpc_dictionary_get_value(categoryOperation, "$in"))
    XCTAssertEqual(xpc_get_type(categoryList), XPC_TYPE_ARRAY)
    var categories = Set<Int64>()
    for index in 0..<xpc_array_get_count(categoryList) {
      categories.insert(xpc_int64_get_value(xpc_array_get_value(categoryList, index)))
    }
    XCTAssertEqual(categories, [2, 3, 4, 6])

    let entitlements = try XCTUnwrap(facts["entitlements"])
    let query = try XCTUnwrap(xpc_dictionary_get_value(entitlements, "$query"))
    XCTAssertEqual(xpc_array_get_count(query), 2)
    let select = xpc_array_get_value(query, 0)
    XCTAssertEqual(xpc_int64_get_value(xpc_array_get_value(select, 0)), 1)
    XCTAssertEqual(xpcString(xpc_array_get_value(select, 1)), "com.apple.developer.device-access")
    let match = xpc_array_get_value(query, 1)
    XCTAssertEqual(xpc_int64_get_value(xpc_array_get_value(match, 0)), 5)
    XCTAssertTrue(xpc_bool_get_value(xpc_array_get_value(match, 1)))
  }

  func testOrAndOptionalPreserveRepeatedFacts() throws {
    let clientEntitlement = try XCTUnwrap(
      HostedPeerEntitlementQuery.exists("com.apple.security.network.client"))
    let expression = HostedPeerCodeExpression.or([
      .fact(.teamIdentifier("TEAMONE")),
      .and([
        .fact(.teamIdentifier("TEAMTWO")),
        .optional(.fact(.entitlement(clientEntitlement))),
      ]),
    ])
    let requirement = try XCTUnwrap(HostedXPCPeerRequirement(lightweight: expression))
    let object = try XCTUnwrap(requirement.makeLightweightCodeRequirementObject())
    let alternatives = try XCTUnwrap(xpc_dictionary_get_value(object, "$or-array"))
    XCTAssertEqual(xpc_array_get_count(alternatives), 2)

    let nestedEntry = xpc_array_get_value(alternatives, 1)
    let nested = xpc_array_get_value(nestedEntry, 1)
    let conjunction = try XCTUnwrap(xpc_dictionary_get_value(nested, "$and-array"))
    XCTAssertEqual(xpc_array_get_count(conjunction), 2)
    let optionalEntry = xpc_array_get_value(conjunction, 1)
    let optionalFact = xpc_array_get_value(optionalEntry, 1)
    XCTAssertNotNil(xpc_dictionary_get_value(optionalFact, "$optional"))
  }

  func testRejectsMalformedRequirements() {
    XCTAssertNil(HostedXPCPeerRequirement(teamIdentifier: ""))
    XCTAssertNil(HostedXPCPeerRequirement(teamIdentifier: "TEAM\0TRUNCATED"))
    XCTAssertNil(HostedXPCPeerRequirement(teamIdentifier: "TEAMONE", validationCategories: []))
    XCTAssertNil(HostedXPCPeerRequirement(sameTeamSigningIdentifier: ""))
    XCTAssertNil(HostedXPCPeerRequirement(platformSigningIdentifier: "\0"))
    XCTAssertNil(HostedXPCPeerRequirement(lightweight: .and([])))
    XCTAssertNil(HostedXPCPeerRequirement(lightweight: .fact(.teamIdentifierAny([]))))
    XCTAssertNil(HostedXPCPeerRequirement(lightweight: .fact(.cdhash([]))))
    XCTAssertNil(HostedPeerEntitlementQuery(steps: []))
    XCTAssertNil(HostedPeerEntitlementQuery.exists(""))
    XCTAssertNil(HostedPeerEntitlementQuery(steps: [.selectIndex(-1)]))
  }

  func testXPCAcceptsEncodedRequirementOnConnection() throws {
    let deviceEntitlement = try XCTUnwrap(
      HostedPeerEntitlementQuery.bool("dev.tessera.tarwin.devices", is: true))
    let requirement = try XCTUnwrap(HostedXPCPeerRequirement(
      teamIdentifier: "8XCUU22SN2",
      signingIdentifier: "dev.tessera.tarwind",
      entitlements: [deviceEntitlement]))
    let connection = xpc_connection_create_mach_service(
      "dev.tessera.tarwind.peer-requirement-test.invalid", nil, 0)
    let channel = XPCDeviceChannel(connection: connection, requiring: requirement)
    XCTAssertNotNil(channel)
    channel?.close()
  }

  func testXPCAcceptsEncodedRequirementOnNamedClientConnection() throws {
    let requirement = try XCTUnwrap(HostedXPCPeerRequirement(
      teamIdentifier: "8XCUU22SN2", signingIdentifier: "dev.tessera.tarwind"))
    let channel = XPCDeviceChannel(
      serviceName: "dev.tessera.tarwind.peer-requirement-client-test.invalid",
      requiring: requirement)
    XCTAssertNotNil(channel)
    channel?.close()
  }

  func testConnectionErrorClassificationUsesExportedErrorObjects() {
    XCTAssertEqual(
      XPCDeviceChannel.connectionEvent(for: XPC_ERROR_CONNECTION_INTERRUPTED),
      .connectionInterrupted)
    XCTAssertEqual(
      XPCDeviceChannel.connectionEvent(for: XPC_ERROR_CONNECTION_INVALID),
      .connectionInvalid)
    XCTAssertEqual(
      XPCDeviceChannel.connectionEvent(for: XPC_ERROR_TERMINATION_IMMINENT),
      .terminationImminent)
    XCTAssertEqual(
      XPCDeviceChannel.connectionEvent(for: XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT),
      .peerCodeSigningRequirement)
    XCTAssertEqual(
      XPCDeviceChannel.connectionEvent(for: xpc_dictionary_create(nil, nil, 0)),
      .unknownError)
  }
}

private func xpcString(_ object: xpc_object_t) -> String? {
  xpc_string_get_string_ptr(object).map { String(cString: $0) }
}
