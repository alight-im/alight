import TarwinSecurity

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

/// Intersect two trusted per-CPU feature sets in the wire encoding.
///
/// Tarwin §5.1 counts a feature as present on a heterogeneous system only when
/// every core has it. Applying this pairwise over the complete CPU inventory
/// yields exactly that common set. Both inputs and the output must use
/// disjoint storage. Inputs are fully validated before anything is written;
/// the result is canonical strictly sorted wire format and may be empty.
/// The returned count is the encoded byte count, including the count field.
public func intersectCPUFeatureSets(
  _ left: UnsafeRawBufferPointer, _ right: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  func validEncoding(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard bytes.count >= 2 else { return false }
    var cursor = WireCursor(reader: ELFReader(bytes: bytes), pos: 0, end: bytes.count)
    return cursor.features() && cursor.pos == cursor.end
  }
  guard let leftMemory = relocationExtent(left.baseAddress, left.count),
    let rightMemory = relocationExtent(right.baseAddress, right.count),
    let outputMemory = relocationExtent(UnsafeRawPointer(output.baseAddress), output.count),
    !leftMemory.overlaps(rightMemory), !leftMemory.overlaps(outputMemory),
    !rightMemory.overlaps(outputMemory), validEncoding(left), validEncoding(right)
  else { return nil }

  let leftReader = ELFReader(bytes: left)
  let rightReader = ELFReader(bytes: right)
  func merge(write: Bool) -> (bytes: Int, count: Int) {
    var l = WireCursor(reader: leftReader, pos: 0, end: left.count)
    var r = WireCursor(reader: rightReader, pos: 0, end: right.count)
    guard let lh = l.take(2), let rh = r.take(2) else { return (2, 0) }
    var lRemain = Int(leftReader.u16(lh))
    var rRemain = Int(rightReader.u16(rh))
    var lName: Range<Int>?
    var rName: Range<Int>?
    var count = 0
    var bytes = 2
    var out = 2
    while (lRemain != 0 || lName != nil) && (rRemain != 0 || rName != nil) {
      if lName == nil {
        lName = l.text()
        lRemain -= 1
      }
      if rName == nil {
        rName = r.text()
        rRemain -= 1
      }
      guard let ln = lName, let rn = rName else { return (bytes, count) }
      switch compareFeatureNames(ln, left, rn, right) {
      case 0:
        if write {
          output[out] = UInt8(truncatingIfNeeded: ln.count)
          output[out + 1] = UInt8(truncatingIfNeeded: ln.count >> 8)
          for i in 0..<ln.count { output[out + 2 + i] = left[ln.lowerBound + i] }
        }
        out += 2 + ln.count
        bytes += 2 + ln.count
        count += 1
        lName = nil
        rName = nil
      case -1:
        lName = nil
      default:
        rName = nil
      }
    }
    return (bytes, count)
  }

  let needed = merge(write: false)
  guard output.count >= needed.bytes else { return nil }
  output[0] = UInt8(truncatingIfNeeded: needed.count)
  output[1] = UInt8(truncatingIfNeeded: needed.count >> 8)
  let written = merge(write: true)
  guard written == needed else { return nil }
  return needed.bytes
}

/// CPU-feature admission outcome. `unsupportedCPUFeature` carries the exact
/// runtime report identity `TVISA-RT-0004`; malformed target or trusted
/// feature evidence has no assigned runtime cause and is `invalid`.
public enum LoaderTargetFeatureAdmissionResult: Equatable {
  case admitted
  case invalid
  case unsupportedCPUFeature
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
public func targetFeatureSetAdmission(
  _ target: UnsafeRawBufferPointer, machine: UInt16,
  trustedFeatures: UnsafeRawBufferPointer
) -> LoaderTargetFeatureAdmissionResult {
  guard target.count > 0, trustedFeatures.count > 0,
    let targetMemory = relocationExtent(target.baseAddress, target.count),
    let trustedMemory = relocationExtent(trustedFeatures.baseAddress, trustedFeatures.count),
    !targetMemory.overlaps(trustedMemory)
  else { return .invalid }
  let targetReader = ELFReader(bytes: target)
  let trustedReader = ELFReader(bytes: trustedFeatures)
  guard targetReader.validTarget(0..<target.count, machine: machine) else { return .invalid }
  var validate = WireCursor(reader: trustedReader, pos: 0, end: trustedFeatures.count)
  guard validate.features(), validate.pos == validate.end else { return .invalid }

  var required = WireCursor(reader: targetReader, pos: 0, end: target.count)
  guard required.text() != nil, let requiredCountAt = required.take(2) else { return .invalid }
  var available = WireCursor(reader: trustedReader, pos: 0, end: trustedFeatures.count)
  guard let availableCountAt = available.take(2) else { return .invalid }
  let availableCount = Int(trustedReader.u16(availableCountAt))
  var availableIndex = 0
  for _ in 0..<Int(targetReader.u16(requiredCountAt)) {
    guard let need = required.text() else { return .invalid }
    var equal = false
    while availableIndex < availableCount {
      guard let have = available.text() else { return .invalid }
      availableIndex += 1
      let order = compareFeatureNames(need, target, have, trustedFeatures)
      if order == 0 {
        equal = true
        break
      }
      if order < 0 { return .unsupportedCPUFeature }
    }
    guard equal else { return .unsupportedCPUFeature }
  }
  return .admitted
}

/// Boolean compatibility wrapper over `targetFeatureSetAdmission`.
public func targetFeatureSetIsSupported(
  _ target: UnsafeRawBufferPointer, machine: UInt16,
  trustedFeatures: UnsafeRawBufferPointer
) -> Bool {
  targetFeatureSetAdmission(target, machine: machine, trustedFeatures: trustedFeatures) == .admitted
}

/// Module-internal CPU-target validation that also returns the canonical
/// signing root already computed during structural validation. Returning it
/// lets authenticated admission avoid a second whole-image hash while keeping
/// the root bound to exactly these immutable bytes.
func inspectSigningCandidateForCPUWithRoot(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer, processVScale: UInt8?,
  authorizedEntitlements: UnsafeRawBufferPointer,
  currentTrain: LoaderTrainVersion, scratch: UnsafeMutableBufferPointer<BlakeCv>
) -> (InspectedImage, BlakeCv)? {
  guard architectureBaselineSupported,
    let imageMemory = relocationExtent(bytes.baseAddress, bytes.count),
    let trustedMemory = relocationExtent(trustedFeatures.baseAddress, trustedFeatures.count),
    let policyMemory = relocationExtent(
      authorizedEntitlements.baseAddress, authorizedEntitlements.count),
    !imageMemory.overlaps(trustedMemory), !imageMemory.overlaps(policyMemory),
    let (image, _, _, signingRoot) = parsedSigningCandidateWithRoot(
      bytes, machine: machine, addressLimit: addressLimit, finalized: finalized,
      requiresEntry: requiresEntry, scratch: scratch),
    let target = image.notes.target, let train = image.notes.train,
    let profile = image.notes.profile, let entitlements = image.notes.entitlements,
    train.lowerBound >= 0, train.upperBound <= bytes.count,
    profile.lowerBound >= 0, profile.upperBound <= bytes.count, profile.count == 2,
    trainNoteIsAdmitted(
      UnsafeRawBufferPointer(rebasing: bytes[train]), profile: bytes[profile.lowerBound],
      current: currentTrain),
    targetFeatureSetIsSupported(
      UnsafeRawBufferPointer(rebasing: bytes[target]), machine: machine,
      trustedFeatures: trustedFeatures),
    targetSVecIsAdmitted(
      UnsafeRawBufferPointer(rebasing: bytes[target]), machine: machine,
      processVScale: processVScale),
    entitlements.lowerBound >= 0, entitlements.upperBound <= bytes.count,
    admittedKernelEntitlements(
      UnsafeRawBufferPointer(rebasing: bytes[entitlements]), profile: bytes[profile.lowerBound],
      authorizedEntitlements: authorizedEntitlements) != nil
  else { return nil }
  return (image, signingRoot)
}

/// Validate a signing candidate and its complete CPU-target feature closure.
///
/// This is still structural admission, not signature verification or authority
/// to execute. The caller must separately authenticate both signatures, the
/// identity chain, platform policy and actual CPU provenance. `currentTrain`
/// is independently established device-train evidence used for note-4 admission.
/// `architectureBaselineSupported` is the architecture layer's evidence for
/// the entire baseline, including requirements that have no TVISA feature
/// name. `trustedFeatures` must be independently derived from the CPU in the
/// wire feature-set encoding and must not share storage with the image. The
/// note's complete closure (including inherited and modifier features) must be
/// a subset of those trusted features. `processVScale` is the caller-established
/// fixed process scale used by `targetSVecIsAdmitted`.
public func inspectSigningCandidateForCPU(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer, processVScale: UInt8?,
  authorizedEntitlements: UnsafeRawBufferPointer,
  currentTrain: LoaderTrainVersion, scratch: UnsafeMutableBufferPointer<BlakeCv>
) -> InspectedImage? {
  inspectSigningCandidateForCPUWithRoot(
    bytes, machine: machine, addressLimit: addressLimit, finalized: finalized,
    requiresEntry: requiresEntry, architectureBaselineSupported: architectureBaselineSupported,
    trustedFeatures: trustedFeatures, processVScale: processVScale,
    authorizedEntitlements: authorizedEntitlements,
    currentTrain: currentTrain, scratch: scratch)?.0
}

