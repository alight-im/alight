private func compareFeatureNames(
  _ left: Range<Int>, _ leftBytes: UnsafeRawBufferPointer,
  _ right: Range<Int>, _ rightBytes: UnsafeRawBufferPointer
) -> Int {
  let count = min(left.count, right.count)
  for i in 0..<count {
    let a = leftBytes[left.lowerBound + i]
    let b = rightBytes[right.lowerBound + i]
    if a != b { return a < b ? -1 : 1 }
  }
  if left.count == right.count { return 0 }
  return left.count < right.count ? -1 : 1
}

/// Check every feature explicitly required by a target note against trusted CPU evidence.
///
/// `target` is the complete type-5 note payload from an already authenticated,
/// structurally validated image. `trustedFeatures` uses the wire feature-set
/// encoding and must come from independent, trusted CPU observation, never
/// from image bytes. Both encodings are strictly sorted, so this is a merge,
/// not a search influenced by image input. The target name, machine and svec
/// bytes must already have passed `validTarget`; this routine validates that
/// structure again but does not define modifier semantics or process svec
/// admission. Inputs whose storage overlaps are rejected: trusted CPU evidence
/// must be independent of the note it is checking.
public func targetFeatureSetIsSupported(
  _ target: UnsafeRawBufferPointer, machine: UInt16,
  trustedFeatures: UnsafeRawBufferPointer
) -> Bool {
  guard target.count > 0, trustedFeatures.count > 0,
    let targetMemory = relocationExtent(target.baseAddress, target.count),
    let trustedMemory = relocationExtent(trustedFeatures.baseAddress, trustedFeatures.count),
    !targetMemory.overlaps(trustedMemory)
  else { return false }
  let targetReader = ELFReader(bytes: target)
  let trustedReader = ELFReader(bytes: trustedFeatures)
  guard targetReader.validTarget(0..<target.count, machine: machine) else { return false }
  var validate = WireCursor(reader: trustedReader, pos: 0, end: trustedFeatures.count)
  guard validate.features(), validate.pos == validate.end else { return false }

  var required = WireCursor(reader: targetReader, pos: 0, end: target.count)
  guard required.text() != nil, let requiredCountAt = required.take(2) else { return false }
  var available = WireCursor(reader: trustedReader, pos: 0, end: trustedFeatures.count)
  guard let availableCountAt = available.take(2) else { return false }
  let availableCount = Int(trustedReader.u16(availableCountAt))
  var availableIndex = 0
  for _ in 0..<Int(targetReader.u16(requiredCountAt)) {
    guard let need = required.text() else { return false }
    var equal = false
    while availableIndex < availableCount {
      guard let have = available.text() else { return false }
      availableIndex += 1
      let order = compareFeatureNames(need, target, have, trustedFeatures)
      if order == 0 {
        equal = true
        break
      }
      if order < 0 { return false }
    }
    guard equal else { return false }
  }
  return true
}
