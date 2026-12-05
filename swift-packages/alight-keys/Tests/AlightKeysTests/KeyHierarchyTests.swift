import Crypto
import Foundation
import Testing
@testable import AlightKeys

@Suite("key hierarchy")
struct KeyHierarchyTests {

  let root = SymmetricKey(size: .bits256)

  @Test func derivationIsDeterministic() throws {
    let path = KeyHierarchy.Path([
      .init("customer", "acme"), .init("user", "u-1"), .init("device", "d-1"),
    ])
    let first = try KeyHierarchy.derive(root: root, path: path)
    let second = try KeyHierarchy.derive(root: root, path: path)
    #expect(first.withUnsafeBytes { Data($0) } == second.withUnsafeBytes { Data($0) })
  }

  @Test func everySegmentSeparates() throws {
    func key(_ segments: [KeyHierarchy.Segment]) throws -> Data {
      try KeyHierarchy.derive(root: root, path: KeyHierarchy.Path(segments))
        .withUnsafeBytes { Data($0) }
    }
    let base = [KeyHierarchy.Segment("customer", "acme"), .init("user", "u-1"), .init("device", "d-1")]
    let reference = try key(base)
    // Change any one segment — customer, user, device — and the key is independent.
    #expect(try key([.init("customer", "other"), .init("user", "u-1"), .init("device", "d-1")]) != reference)
    #expect(try key([.init("customer", "acme"), .init("user", "u-2"), .init("device", "d-1")]) != reference)
    #expect(try key([.init("customer", "acme"), .init("user", "u-1"), .init("device", "d-2")]) != reference)
    // A different root is a different hierarchy entirely.
    let other = try KeyHierarchy.derive(root: SymmetricKey(size: .bits256), path: KeyHierarchy.Path(base))
    #expect(other.withUnsafeBytes { Data($0) } != reference)
  }

  @Test func anIntermediateKeyDerivesItsSubtreeAndNothingElse() throws {
    // The property the hierarchy exists for: handing a customer key down
    // lets the customer derive its devices, never another customer's.
    let customerPath = KeyHierarchy.Path([.init("customer", "acme")])
    let customerKey = try KeyHierarchy.derive(root: root, path: customerPath)
    let fromRoot = try KeyHierarchy.derive(
      root: root, path: customerPath.appending("user", "u-1"))
    let fromCustomer = try KeyHierarchy.derive(
      root: customerKey, path: KeyHierarchy.Path([.init("user", "u-1")]))
    #expect(fromRoot.withUnsafeBytes { Data($0) } == fromCustomer.withUnsafeBytes { Data($0) })
  }

  @Test func hourlyKeysRotateAndDoNotRepeat() throws {
    let key = SymmetricKey(size: .bits256)
    let first = try KeyHierarchy.hourly(key: key, purpose: "test", hour: 100)
    let second = try KeyHierarchy.hourly(key: key, purpose: "test", hour: 101)
    let otherPurpose = try KeyHierarchy.hourly(key: key, purpose: "other", hour: 100)
    #expect(first.withUnsafeBytes { Data($0) } != second.withUnsafeBytes { Data($0) })
    #expect(first.withUnsafeBytes { Data($0) } != otherPurpose.withUnsafeBytes { Data($0) })
  }

  @Test func acceptanceWindowHoldsTheCurrentAndPreviousHour() {
    let window = KeyHierarchy.acceptanceWindow()
    let hour = KeyHierarchy.epochHour()
    #expect(window.contains(hour))
    #expect(window.contains(hour - 1))
    #expect(!window.contains(hour + 1))
    #expect(!window.contains(hour - 2))
  }

  @Test func nulInASegmentIsRefused() {
    #expect(throws: KeyHierarchy.KeyError.self) {
      _ = try KeyHierarchy.derive(
        root: root, path: KeyHierarchy.Path([.init("customer", "a\0b")]))
    }
  }
}

@Suite("key seal")
struct KeySealTests {
  let key = SymmetricKey(size: .bits256)
  let plaintext = Data("the crown jewels".utf8)

  @Test func roundTrip() throws {
    let sealed = try KeySeal.seal(plaintext, with: key, context: "test")
    #expect(try KeySeal.open(sealed, with: key, context: "test") == plaintext)
  }

  @Test func emptyPlaintextRoundTrips() throws {
    let sealed = try KeySeal.seal(Data(), with: key, context: "test")
    #expect(try KeySeal.open(sealed, with: key, context: "test") == Data())
  }

  @Test func aWrongContextFailsLikeAWrongKey() throws {
    let sealed = try KeySeal.seal(plaintext, with: key, context: "test")
    #expect(throws: KeySeal.SealError.wrongKeyOrContext) {
      _ = try KeySeal.open(sealed, with: key, context: "other")
    }
    #expect(throws: KeySeal.SealError.wrongKeyOrContext) {
      _ = try KeySeal.open(sealed, with: SymmetricKey(size: .bits256), context: "test")
    }
  }

  @Test func aTamperedCiphertextFails() throws {
    var sealed = try KeySeal.seal(plaintext, with: key, context: "test")
    sealed[sealed.count - 1] ^= 1
    #expect(throws: KeySeal.SealError.wrongKeyOrContext) {
      _ = try KeySeal.open(sealed, with: key, context: "test")
    }
  }
}

@Suite("pair keys")
struct PairKeyTests {

  @Test func thePairHasNoDirection() {
    let one = PairKey(device: "d-a", device: "d-b", key: SymmetricKey(size: .bits256), hour: 10)
    #expect(one.devices.first == "d-a")
    #expect(one.devices.second == "d-b")
    let two = PairKey(device: "d-b", device: "d-a", key: SymmetricKey(size: .bits256), hour: 10)
    #expect(two.devices == one.devices)
  }

}
