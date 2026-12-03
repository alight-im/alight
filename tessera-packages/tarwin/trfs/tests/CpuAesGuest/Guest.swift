import TRFS

// Runs on the bare processor: the instruction cipher against the portable
// cipher over the same keys, tweaks and data. Zero means every comparison
// held; any other value names the step that did not. The boot stub prints
// the step as the character that many places after "0".

private struct Sequence {
  var state: UInt64
  mutating func next() -> UInt8 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return UInt8(truncatingIfNeeded: state >> 24)
  }
}

private func same(_ a: UnsafeMutableRawBufferPointer, _ b: UnsafeMutableRawBufferPointer) -> Bool {
  var difference = UInt8(0)
  for i in 0..<a.count { difference |= a[i] ^ b[i] }
  return difference == 0
}

/// `scratch` is page-aligned storage of 5 + `volumeGuestPages` pages.
@_cdecl("cpu_aes_guest") public func cpuAesGuest(_ scratch: UnsafeMutableRawPointer) -> UInt64 {
  let unit = 4096
  let plain = UnsafeMutableRawBufferPointer(start: scratch, count: unit)
  let fast = UnsafeMutableRawBufferPointer(start: scratch + unit, count: unit)
  let slow = UnsafeMutableRawBufferPointer(start: scratch + 2 * unit, count: unit)
  let back = UnsafeMutableRawBufferPointer(start: scratch + 3 * unit, count: unit)
  let keys = UnsafeMutableRawBufferPointer(start: scratch + 4 * unit, count: 64)
  var sequence = Sequence(state: 0x9E37_79B9_7F4A_7C15)
  guard TrfsCpuAes.present(riscvScalarCrypto: true) else { return 1 }
  var round = UInt64(0)
  while round < 24 {
    for i in 0..<64 { keys[i] = sequence.next() }
    for i in 0..<unit { plain[i] = sequence.next() }
    let tweakKey = UnsafeRawBufferPointer(rebasing: keys[0..<32])
    let dataKey = UnsafeRawBufferPointer(rebasing: keys[32..<64])
    guard
      var cpu = TrfsCpuAesXtsCipher(
        keyObject: round + 1, tweakKey: tweakKey, dataKey: dataKey,
        bracket: TrfsOwnedVectorState(), riscvScalarCrypto: true),
      var portable = TrfsAes256XtsCipher(
        keyObject: round + 1, tweakKey: tweakKey, dataKey: dataKey)
    else { return 2 }
    var blocks = 1
    while blocks <= unit / 16 {
      let n = blocks * 16
      let source = UnsafeRawBufferPointer(rebasing: plain[0..<n])
      let a = UnsafeMutableRawBufferPointer(rebasing: fast[0..<n])
      let b = UnsafeMutableRawBufferPointer(rebasing: slow[0..<n])
      let c = UnsafeMutableRawBufferPointer(rebasing: back[0..<n])
      let tweak = (round << 40) | UInt64(blocks)
      guard cpu.unit(from: source, to: a, tweak: tweak, decrypt: false),
        portable.unit(from: source, to: b, tweak: tweak, decrypt: false)
      else { return 3 }
      guard same(a, b) else { return 4 }
      guard cpu.unit(from: UnsafeRawBufferPointer(a), to: c, tweak: tweak, decrypt: true)
      else { return 5 }
      guard same(c, UnsafeMutableRawBufferPointer(rebasing: plain[0..<n])) else { return 6 }
      // In place, the way the sector path decrypts a staged sector.
      guard cpu.unit(from: UnsafeRawBufferPointer(b), to: b, tweak: tweak, decrypt: true)
      else { return 7 }
      guard same(b, c) else { return 8 }
      blocks = blocks < 9 ? blocks + 1 : blocks * 2 - 3
      if blocks > unit / 16, n != unit { blocks = unit / 16 }
    }
    let block = CipherBlock(low: round &* 0x0123_4567_89AB_CDEF, high: ~round)
    guard cpu.encryptTweak(block) == portable.encryptTweak(block),
      let sealed = cpu.data(block, decrypt: false), sealed == portable.data(block, decrypt: false),
      cpu.data(sealed, decrypt: true) == block
    else { return 9 }
    cpu.eraseKeyframes()
    portable.eraseKeyframes()
    round += 1
  }
  return volumeGuest(scratch + 5 * unit)
}
