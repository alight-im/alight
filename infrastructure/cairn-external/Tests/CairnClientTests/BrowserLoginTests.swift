import Foundation
import Testing

@testable import CairnExternalFramework

@Suite("browser CLI login callbacks")
struct BrowserLoginTests {
  @Test func theIssuedLifetimeIsAcceptedWithTheCredential() throws {
    let credential = try #require(
      BrowserLogin.validCallback(
        "state=abc123&token=cairn_cli_valid-token&expires_in_days=90",
        expectedState: "abc123"))
    #expect(credential.token == "cairn_cli_valid-token")
    #expect(credential.expiresAt != nil)
  }

  @Test func aCallbackWithoutALifetimeStaysBackwardCompatible() throws {
    let credential = try #require(
      BrowserLogin.validCallback(
        "state=abc123&token=cairn_cli_valid-token",
        expectedState: "abc123"))
    #expect(credential.expiresAt == nil)
  }

  @Test func unexpectedDuplicateAndMalformedFieldsAreRejected() {
    let valid = "state=abc123&token=cairn_cli_valid-token&expires_in_days=90"
    #expect(BrowserLogin.validCallback("\(valid)&extra=1", expectedState: "abc123") == nil)
    #expect(BrowserLogin.validCallback("\(valid)&expires_in_days=90", expectedState: "abc123") == nil)
    #expect(
      BrowserLogin.validCallback(
        "state=abc123&token=cairn_cli_valid-token&expires_in_days=zero",
        expectedState: "abc123") == nil)
    #expect(BrowserLogin.validCallback(valid, expectedState: "other") == nil)
  }
}
