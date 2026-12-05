private func featureListContains(
  _ list: StaticString, _ name: Range<Int>, bytes: UnsafeRawBufferPointer
) -> Bool {
  var from = 0
  for end in 0...list.utf8CodeUnitCount
  where end == list.utf8CodeUnitCount || list.utf8Start[end] == 32 {
    if end - from == name.count {
      var equal = true
      for i in 0..<name.count
      where list.utf8Start[from + i] != bytes[name.lowerBound + i] {
        equal = false
      }
      if equal { return true }
    }
    from = end + 1
  }
  return false
}

private struct TargetClosureDefinition {
  let machine: UInt16
  let features: StaticString
  let count: Int
  let scale: UInt8
}

private func targetClosureDefinition(
  _ name: Range<Int>, bytes: UnsafeRawBufferPointer, machine: UInt16
) -> TargetClosureDefinition? {
  let reader = ELFReader(bytes: bytes)
  let definition: TargetClosureDefinition?
  if reader.nameEquals(name, "aarch64.base") {
    definition = TargetClosureDefinition(
      machine: ElfMachine.aarch64,
      features: "bti crc dotprod fcma flagm flagm2 fp16 frintts jscvt lse lse2 pauth rcpc rcpc2 rdm sb ssbs",
      count: 17, scale: 1)
  } else if reader.nameEquals(name, "aarch64.v86") {
    definition = TargetClosureDefinition(
      machine: ElfMachine.aarch64,
      features: "aes bf16 bti crc dotprod fcma fhm flagm flagm2 fp16 frintts i8mm jscvt lse lse2 pauth pmull rcpc rcpc2 rdm sb sha1 sha2 sha3 sha512 ssbs",
      count: 26, scale: 1)
  } else if reader.nameEquals(name, "aarch64.v9") {
    definition = TargetClosureDefinition(
      machine: ElfMachine.aarch64,
      features: "aes bf16 bti crc dotprod fcma fhm flagm flagm2 fp16 frintts i8mm jscvt lse lse2 pauth pmull rcpc rcpc2 rdm sb sha1 sha2 sha3 sha512 ssbs sve2",
      count: 27, scale: 0)
  } else if reader.nameEquals(name, "x64.v3") {
    definition = TargetClosureDefinition(
      machine: ElfMachine.x64,
      features: "aes avx avx2 bmi1 bmi2 cx16 erms f16c fma ibt lahf_sahf lzcnt movbe pclmul popcnt rdrand rdseed shstk sse3 sse4_1 sse4_2 ssse3 vaes vpclmulqdq xsave",
      count: 25, scale: 2)
  } else if reader.nameEquals(name, "x64.v4") {
    definition = TargetClosureDefinition(
      machine: ElfMachine.x64,
      features: "aes avx avx2 avx512bw avx512cd avx512dq avx512f avx512vl bmi1 bmi2 cx16 erms f16c fma ibt lahf_sahf lzcnt movbe pclmul popcnt rdrand rdseed shstk sse3 sse4_1 sse4_2 ssse3 vaes vpclmulqdq xsave",
      count: 30, scale: 4)
  } else if reader.nameEquals(name, "x64.avx10_2") {
    definition = TargetClosureDefinition(
      machine: ElfMachine.x64,
      features: "aes avx avx10_1 avx10_2 avx2 avx512bf16 avx512bitalg avx512bw avx512cd avx512dq avx512f avx512fp16 avx512ifma avx512vbmi avx512vbmi2 avx512vl avx512vnni avx512vpopcntdq bmi1 bmi2 cx16 erms f16c fma ibt lahf_sahf lzcnt movbe pclmul popcnt rdrand rdseed shstk sse3 sse4_1 sse4_2 ssse3 vaes vpclmulqdq xsave",
      count: 40, scale: 4)
  } else if reader.nameEquals(name, "x64.apx") {
    definition = TargetClosureDefinition(
      machine: ElfMachine.x64,
      features: "aes apx_f avx avx10_1 avx10_2 avx2 avx512bf16 avx512bitalg avx512bw avx512cd avx512dq avx512f avx512fp16 avx512ifma avx512vbmi avx512vbmi2 avx512vl avx512vnni avx512vpopcntdq bmi1 bmi2 cx16 erms f16c fma ibt lahf_sahf lzcnt movbe pclmul popcnt rdrand rdseed shstk sse3 sse4_1 sse4_2 ssse3 vaes vpclmulqdq xsave",
      count: 41, scale: 4)
  } else if reader.nameEquals(name, "rv64.base") {
    definition = TargetClosureDefinition(
      machine: ElfMachine.rv64,
      features: "supm v zawrs zba zbb zbs zcb zcmop zfa zfhmin zicbom zicbop zicboz zicfilp zicfiss zicond zihintntl zihintpause zimop zvbb zvfhmin zvkt",
      count: 22, scale: 0)
  } else if reader.nameEquals(name, "rv64.zvk") {
    definition = TargetClosureDefinition(
      machine: ElfMachine.rv64,
      features: "supm v zacas zawrs zba zbb zbc zbs zcb zcmop zfa zfh zfhmin zicbom zicbop zicboz zicfilp zicfiss zicond zihintntl zihintpause zimop zvbb zvbc zvfh zvfhmin zvkg zvkned zvknhb zvkt",
      count: 30, scale: 0)
  } else {
    definition = nil
  }
  guard let definition, definition.machine == machine else { return nil }
  return definition
}

private func modifierDefinition(
  _ name: Range<Int>, bytes: UnsafeRawBufferPointer, machine: UInt16
) -> (features: StaticString, count: Int, bit: UInt8)? {
  let reader = ELFReader(bytes: bytes)
  if machine == ElfMachine.aarch64 {
    if reader.nameEquals(name, "mte") { return ("mte mte3", 2, 1) }
    if reader.nameEquals(name, "fpac") { return ("fpac", 1, 2) }
    if reader.nameEquals(name, "gcs") { return ("gcs", 1, 4) }
    if reader.nameEquals(name, "sme2") { return ("sme sme2", 2, 8) }
  } else if machine == ElfMachine.x64, reader.nameEquals(name, "amx") {
    return ("amx_bf16 amx_int8 amx_tile", 3, 1)
  }
  return nil
}

/// Check that a target note carries exactly the complete TVISA §30 feature
/// closure implied by its base target and modifiers. A tuning suffix is
/// accepted only as nonempty non-semantic text; TVISA-TUNING.md is not part
/// of the owned normative material, so this does not recognize tuning names.
func targetFeatureClosureMatches(_ descriptor: UnsafeRawBufferPointer, machine: UInt16) -> Bool {
  let reader = ELFReader(bytes: descriptor)
  var validate = WireCursor(reader: reader, pos: 0, end: descriptor.count)
  guard validate.text() != nil, validate.features(), validate.take(2) != nil,
    validate.pos == validate.end
  else { return false }

  var cursor = WireCursor(reader: reader, pos: 0, end: descriptor.count)
  guard let name = cursor.text(), let countAt = cursor.take(2) else { return false }
  var baseEnd = name.lowerBound
  while baseEnd < name.upperBound && descriptor[baseEnd] != 43 && descriptor[baseEnd] != 58 {
    baseEnd += 1
  }
  guard let base = targetClosureDefinition(
    name.lowerBound..<baseEnd, bytes: descriptor, machine: machine)
  else { return false }

  var modifierEnd = name.upperBound
  var tuning = false
  for i in baseEnd..<name.upperBound where descriptor[i] == 58 {
    modifierEnd = i
    tuning = true
    break
  }
  if tuning {
    guard modifierEnd + 1 < name.upperBound else { return false }
    for i in (modifierEnd + 1)..<name.upperBound where descriptor[i] == 58 { return false }
  }

  var expected = base.count
  var seen: UInt8 = 0
  var extra0: StaticString?
  var extra1: StaticString?
  var extra2: StaticString?
  var extra3: StaticString?
  var extras = 0
  var pos = baseEnd
  while pos < modifierEnd {
    guard descriptor[pos] == 43, pos + 1 < modifierEnd else { return false }
    var end = pos + 1
    while end < modifierEnd && descriptor[end] != 43 { end += 1 }
    guard end > pos + 1,
      let modifier = modifierDefinition((pos + 1)..<end, bytes: descriptor, machine: machine),
      seen & modifier.bit == 0
    else { return false }
    seen |= modifier.bit
    expected += modifier.count
    if extras == 0 { extra0 = modifier.features }
    else if extras == 1 { extra1 = modifier.features }
    else if extras == 2 { extra2 = modifier.features }
    else if extras == 3 { extra3 = modifier.features }
    else { return false }
    extras += 1
    pos = end
  }
  guard pos == modifierEnd, Int(reader.u16(countAt)) == expected else { return false }

  // Copy into immutable bindings before capturing: a nested function's
  // capture of an outer `var` boxes it on the heap, and the freestanding
  // loader allocates nothing.
  let modifierFeatures0 = extra0
  let modifierFeatures1 = extra1
  let modifierFeatures2 = extra2
  let modifierFeatures3 = extra3
  func inBaseOrModifier(_ feature: Range<Int>) -> Bool {
    if featureListContains(base.features, feature, bytes: descriptor) { return true }
    if let modifierFeatures0, featureListContains(modifierFeatures0, feature, bytes: descriptor) {
      return true
    }
    if let modifierFeatures1, featureListContains(modifierFeatures1, feature, bytes: descriptor) {
      return true
    }
    if let modifierFeatures2, featureListContains(modifierFeatures2, feature, bytes: descriptor) {
      return true
    }
    if let modifierFeatures3, featureListContains(modifierFeatures3, feature, bytes: descriptor) {
      return true
    }
    return false
  }
  for _ in 0..<expected {
    guard let feature = cursor.text(), inBaseOrModifier(feature) else { return false }
  }
  guard let scaleAt = cursor.take(2), cursor.pos == cursor.end else { return false }
  return descriptor[scaleAt] == (base.scale == 0 ? 0 : 1) && descriptor[scaleAt + 1] == base.scale
}
