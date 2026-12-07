import TarwinLoader

/// Apply `mutate` to an unsigned test image and recompute note 1 honestly.
/// Behavioral validation tests use this to construct malformed authenticated
/// bytes; the digest is never copied from producer evidence after mutation.
func restampUnsignedImageForValidationTests(
  _ image: [UInt8], mutate: (inout [UInt8]) -> Void
) -> [UInt8]? {
  func u16(_ at: Int) -> Int { Int(image[at]) | Int(image[at + 1]) << 8 }
  func u32(_ at: Int) -> Int {
    var value = 0
    for index in 0..<4 { value |= Int(image[at + index]) << (index * 8) }
    return value
  }
  func u64(_ at: Int) -> Int {
    var value = 0
    for index in 0..<8 { value |= Int(image[at + index]) << (index * 8) }
    return value
  }
  guard image.count >= 64 else { return nil }
  let programsAt = u64(32)
  let programCount = u16(56)
  var noteProgram: Int?
  for index in 0..<programCount {
    let at = programsAt + index * 56
    guard at + 56 <= image.count else { return nil }
    if u32(at) == 4 { noteProgram = at }
  }
  guard let noteProgram else { return nil }
  let notesAt = u64(noteProgram + 8)
  let notesEnd = notesAt + u64(noteProgram + 32)
  guard notesAt >= 0, notesEnd <= image.count else { return nil }
  var position = notesAt
  var buildIDAt: Int?
  while position < notesEnd {
    guard position + 12 <= notesEnd else { return nil }
    let nameBytes = u32(position)
    let descriptorBytes = u32(position + 4)
    let type = u32(position + 8)
    let descriptorAt = position + 12 + ((nameBytes + 3) & ~3)
    guard descriptorAt + descriptorBytes <= notesEnd else { return nil }
    if type == 1 { buildIDAt = descriptorAt }
    position = descriptorAt + ((descriptorBytes + 3) & ~3)
  }
  guard position == notesEnd, let buildIDAt, buildIDAt + 32 <= image.count else { return nil }
  var output = image
  mutate(&output)
  for index in 0..<32 { output[buildIDAt + index] = 0 }
  var scratch = [BlakeCv](
    repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0), count: 64)
  let root = output.withUnsafeBytes { bytes in
    scratch.withUnsafeMutableBufferPointer { buffer in
      unsignedBuildID(bytes, descriptor: buildIDAt..<(buildIDAt + 32), scratch: buffer)
    }
  }
  guard let root else { return nil }
  for (wordIndex, word) in [root.w0, root.w1, root.w2, root.w3, root.w4, root.w5, root.w6, root.w7]
    .enumerated()
  {
    for byte in 0..<4 {
      output[buildIDAt + wordIndex * 4 + byte] = UInt8(truncatingIfNeeded: word >> (byte * 8))
    }
  }
  return output
}
