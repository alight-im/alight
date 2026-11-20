// BLAKE3 compression and derive_key for the manager's bounded canonical
// identity material. Based on BLAKE3-team/BLAKE3 1.8.2 reference_impl
// (CC0-1.0). This is internal because DeviceKit needs only derive_key; the
// stable-identity format fixes both context strings, so callers cannot turn
// this into a general-purpose or streaming hash interface.

struct StableIdentityBlakeCv {
  let w0: UInt32
  let w1: UInt32
  let w2: UInt32
  let w3: UInt32
  let w4: UInt32
  let w5: UInt32
  let w6: UInt32
  let w7: UInt32
}

private typealias Cv = StableIdentityBlakeCv

private struct Block {
  let low: Cv
  let high: Cv
}

private struct Mix {
  let a: UInt32
  let b: UInt32
  let c: UInt32
  let d: UInt32
}

private let initialCv = Cv(
  w0: 0x6a09_e667, w1: 0xbb67_ae85, w2: 0x3c6e_f372, w3: 0xa54f_f53a,
  w4: 0x510e_527f, w5: 0x9b05_688c, w6: 0x1f83_d9ab, w7: 0x5be0_cd19)

private func rotateRight(_ word: UInt32, _ bits: UInt32) -> UInt32 {
  (word >> bits) | (word << (32 - bits))
}

private func mix(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32, _ x: UInt32, _ y: UInt32)
  -> Mix
{
  let a1 = a &+ b &+ x
  let d1 = rotateRight(d ^ a1, 16)
  let c1 = c &+ d1
  let b1 = rotateRight(b ^ c1, 12)
  let a2 = a1 &+ b1 &+ y
  let d2 = rotateRight(d1 ^ a2, 8)
  let c2 = c1 &+ d2
  return Mix(a: a2, b: rotateRight(b1 ^ c2, 7), c: c2, d: d2)
}

private func round(_ state: Block, _ message: Block) -> Block {
  let c0 = mix(
    state.low.w0, state.low.w4, state.high.w0, state.high.w4, message.low.w0, message.low.w1)
  let c1 = mix(
    state.low.w1, state.low.w5, state.high.w1, state.high.w5, message.low.w2, message.low.w3)
  let c2 = mix(
    state.low.w2, state.low.w6, state.high.w2, state.high.w6, message.low.w4, message.low.w5)
  let c3 = mix(
    state.low.w3, state.low.w7, state.high.w3, state.high.w7, message.low.w6, message.low.w7)
  let d0 = mix(c0.a, c1.b, c2.c, c3.d, message.high.w0, message.high.w1)
  let d1 = mix(c1.a, c2.b, c3.c, c0.d, message.high.w2, message.high.w3)
  let d2 = mix(c2.a, c3.b, c0.c, c1.d, message.high.w4, message.high.w5)
  let d3 = mix(c3.a, c0.b, c1.c, c2.d, message.high.w6, message.high.w7)
  return Block(
    low: Cv(
      w0: d0.a, w1: d1.a, w2: d2.a, w3: d3.a,
      w4: d3.b, w5: d0.b, w6: d1.b, w7: d2.b),
    high: Cv(
      w0: d2.c, w1: d3.c, w2: d0.c, w3: d1.c,
      w4: d1.d, w5: d2.d, w6: d3.d, w7: d0.d))
}

private func permute(_ message: Block) -> Block {
  Block(
    low: Cv(
      w0: message.low.w2, w1: message.low.w6, w2: message.low.w3, w3: message.high.w2,
      w4: message.low.w7, w5: message.low.w0, w6: message.low.w4, w7: message.high.w5),
    high: Cv(
      w0: message.low.w1, w1: message.high.w3, w2: message.high.w4, w3: message.low.w5,
      w4: message.high.w1, w5: message.high.w6, w6: message.high.w7, w7: message.high.w0))
}

private func compress(_ cv: Cv, _ message: Block, counter: UInt64, length: UInt32, flags: UInt32)
  -> Cv
{
  var state = Block(
    low: cv,
    high: Cv(
      w0: initialCv.w0, w1: initialCv.w1, w2: initialCv.w2, w3: initialCv.w3,
      w4: UInt32(counter & 0xffff_ffff), w5: UInt32(counter >> 32), w6: length, w7: flags))
  var schedule = message
  for index in 0..<7 {
    state = round(state, schedule)
    if index < 6 { schedule = permute(schedule) }
  }
  return Cv(
    w0: state.low.w0 ^ state.high.w0, w1: state.low.w1 ^ state.high.w1,
    w2: state.low.w2 ^ state.high.w2, w3: state.low.w3 ^ state.high.w3,
    w4: state.low.w4 ^ state.high.w4, w5: state.low.w5 ^ state.high.w5,
    w6: state.low.w6 ^ state.high.w6, w7: state.low.w7 ^ state.high.w7)
}

private func words(_ input: [UInt8], offset: Int, count: Int) -> Block {
  var littleEndian = [UInt32](repeating: 0, count: 16)
  for index in 0..<count {
    littleEndian[index / 4] |= UInt32(input[offset + index]) << UInt32((index & 3) * 8)
  }
  return Block(
    low: Cv(
      w0: littleEndian[0], w1: littleEndian[1], w2: littleEndian[2], w3: littleEndian[3],
      w4: littleEndian[4], w5: littleEndian[5], w6: littleEndian[6], w7: littleEndian[7]),
    high: Cv(
      w0: littleEndian[8], w1: littleEndian[9], w2: littleEndian[10], w3: littleEndian[11],
      w4: littleEndian[12], w5: littleEndian[13], w6: littleEndian[14], w7: littleEndian[15]))
}

/// One BLAKE3 chunk (at most 1024 bytes). Counter is zero because a chunk is
/// a complete input here; CHUNK_START, CHUNK_END and ROOT are exact.
private func chunk(_ input: [UInt8], key: Cv, mode: UInt32) -> Cv {
  var cv = key
  var offset = 0
  repeat {
    let count = min(64, input.count - offset)
    let end = offset + count
    var flags = mode
    if offset == 0 { flags |= 1 }
    if end == input.count { flags |= 2 | 8 }
    cv = compress(
      cv, words(input, offset: offset, count: count), counter: 0, length: UInt32(count),
      flags: flags)
    offset = end
  } while offset < input.count
  return cv
}

/// BLAKE3 `derive_key`, 32-byte chaining value output, for the bounded inputs
/// used by stable identity derivation. Inputs larger than one chunk are
/// rejected rather than silently changing the algorithm.
func stableIdentityDeriveBlake3Key(context: [UInt8], material: [UInt8]) -> StableIdentityBlakeCv? {
  guard !context.isEmpty, context.count <= 1024, material.count <= 1024 else { return nil }
  let contextKey = chunk(context, key: initialCv, mode: 32)
  return chunk(material, key: contextKey, mode: 64)
}
