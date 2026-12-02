import Foundation
import Testing
@testable import Tarboot

private func placementHex(_ bytes: [UInt8]) -> String {
  bytes.map { String(format: "%02x", $0) }.joined()
}

@Test func bootPlacementStreamMatchesRatchetingChaChaVector() {
  let key = [UInt8](repeating: 0, count: 32)
  key.withUnsafeBytes { seed in
    guard var stream = BootChaChaStream(seed: seed) else {
      Issue.record("placement stream rejected a 32-byte key")
      return
    }
    var bytes = [UInt8](repeating: 0, count: 63)
    bytes.withUnsafeMutableBytes { stream.fill($0) }
    stream.erase()
    // Same RFC 8439-based ratcheting stream vector as TarwinRandomCore.
    #expect(
      placementHex(bytes)
        == "da41597c5157488d7724e03fb8d84a376a43b8f41518a11cc387b669b2ee6586"
          + "afbdad2845b93cdbb2fe6463d2fe162adae0f6e676f0494218f5ce0596e79f")
  }
}

@Test func placementWordsAreConditionedAndRepeatablePerSeed() {
  func words(fill: UInt8) -> [UInt64] {
    let seed = [UInt8](repeating: fill, count: 64)
    return seed.withUnsafeBytes { bytes in
      guard var randomness = BootPlacementRandomness(seed: bytes) else { return [] }
      var result: [UInt64] = []
      for _ in 0..<8 { result.append(randomness.word()) }
      randomness.erase()
      return result
    }
  }
  let zeros = words(fill: 0)
  #expect(zeros.count == 8)
  #expect(zeros == words(fill: 0))
  #expect(zeros != words(fill: 1))
  #expect(zeros.contains(where: { $0 != 0 }))
  #expect(Set(zeros).count > 1)
}
