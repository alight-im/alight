func baselineCPUDefinition(
  _ machine: UInt16
) -> (target: StaticString, features: StaticString, scale: UInt8, count: UInt16)? {
  switch machine {
  case ElfMachine.aarch64:
    return (
      "aarch64.base",
      "bti crc dotprod fcma flagm flagm2 fp16 frintts jscvt lse lse2 pauth rcpc rcpc2 rdm sb ssbs",
      1, 17
    )
  case ElfMachine.x64:
    return (
      "x64.v3",
      "aes avx avx2 bmi1 bmi2 cx16 erms f16c fma ibt lahf_sahf lzcnt movbe pclmul popcnt rdrand rdseed shstk sse3 sse4_1 sse4_2 ssse3 vaes vpclmulqdq xsave",
      2, 25
    )
  case ElfMachine.rv64:
    return (
      "rv64.base",
      "supm v zawrs zba zbb zbs zcb zcmop zfa zfhmin zicbom zicbop zicboz zicfilp zicfiss zicond zihintntl zihintpause zimop zvbb zvfhmin zvkt",
      0, 22
    )
  default: return nil
  }
}

/// Byte count of the wire feature-set encoding for an architecture baseline.
/// Unknown machines have no encoding.
public func baselineCPUFeatureSetByteCount(_ machine: UInt16) -> Int {
  guard let definition = baselineCPUDefinition(machine) else { return 0 }
  let features = definition.features
  var bytes = 2
  var from = 0
  for end in 0...features.utf8CodeUnitCount
  where end == features.utf8CodeUnitCount || features.utf8Start[end] == 32 {
    bytes += 2 + end - from
    from = end + 1
  }
  return bytes
}

/// Write the canonical wire feature set for an admitted architecture baseline.
///
/// This is an encoding primitive only: it does not inspect or establish CPU
/// support. Use it only after the architecture layer has independently accepted
/// the entire baseline, including requirements that have no TVISA feature name.
/// The output is suitable as trusted evidence for a baseline target. Nonbaseline
/// modifiers require independently established additional feature names and a
/// sorted superset encoding. Nothing is written when the output is too small
/// or its extent wraps.
public func writeBaselineCPUFeatureSet(
  _ machine: UInt16, into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard let definition = baselineCPUDefinition(machine) else { return nil }
  let features = definition.features
  let count = definition.count
  let needed = baselineCPUFeatureSetByteCount(machine)
  guard output.count >= needed,
    relocationExtent(UnsafeRawPointer(output.baseAddress), needed) != nil
  else { return nil }
  output[0] = UInt8(count)
  output[1] = UInt8(count >> 8)
  var pos = 2
  var from = 0
  for end in 0...features.utf8CodeUnitCount
  where end == features.utf8CodeUnitCount || features.utf8Start[end] == 32 {
    let length = end - from
    output[pos] = UInt8(length)
    output[pos + 1] = UInt8(length >> 8)
    for i in 0..<length {
      output[pos + 2 + i] = features.utf8Start[from + i]
    }
    pos += 2 + length
    from = end + 1
  }
  return pos
}

/// tarboot's optional-feature bit positions for TVISA user features decoded
/// from AArch64 feature registers. Bits 0...15 remain the kernel architecture
/// package's machine-control feature positions documented by
/// `AArch64ProcessorAdmission`.
public enum AArch64BootOptionalFeatureBit {
  public static let rng: UInt64 = 1 << 16
  public static let aes: UInt64 = 1 << 17
  public static let pmull: UInt64 = 1 << 18
  public static let sha1: UInt64 = 1 << 19
  public static let sha2: UInt64 = 1 << 20
  public static let sha3: UInt64 = 1 << 21
  public static let sha512: UInt64 = 1 << 22
  public static let fhm: UInt64 = 1 << 23
  public static let bf16: UInt64 = 1 << 24
  public static let i8mm: UInt64 = 1 << 25
}


/// Canonical machine-wide x64 optional-feature evidence after pairwise
/// intersection. AVX10 vector-length rows participate in the intersection so
/// a heterogeneous machine cannot keep the AVX10 publication closure when no
/// one vector length is common to every CPU. The width rows themselves are
/// machine evidence, never TVISA feature names.
public func x64CanonicalCommonOptionalFeatures(_ bits: UInt64) -> UInt64 {
  var canonical = bits
  let widths = bits & ((1 << 4) | (1 << 5) | (1 << 6))
  if widths == 0 { canonical &= ~X64BootOptionalFeatureBit.avx10Closure }
  return canonical
}

/// x64 optional-feature positions preserved by boot-time processor admission.
/// The closure positions are TVISA feature evidence (decisions BO-088 through
/// BO-100); the AVX10 width positions are machine evidence used only to make
/// the closure's machine-wide intersection exact and are never encoded as
/// feature names.
public enum X64BootOptionalFeatureBit {
  /// Evidence for the complete feature set `x64.v4` adds to `x64.v3`: the
  /// AVX-512 foundation, byte and word, conflict, doubleword and quadword
  /// and vector-length subsets, with the XSAVE state components of the wide
  /// vectors.
  public static let avx512Closure: UInt64 = 1 << 0
  /// Evidence for the complete feature set the `amx` modifier adds: the
  /// tile, int8 and bf16 instruction subsets, with the XSAVE tile
  /// configuration and tile-data state components.
  public static let amxClosure: UInt64 = 1 << 1
  /// Evidence for the complete AVX10.2 publication closure: the AVX10
  /// architecture bit, version at least two, at least one implemented vector
  /// length, every AVX-512 subset `x64.avx10_2` names, and the wide-vector
  /// XSAVE state components. Machine-wide use additionally requires a vector
  /// length common to every CPU, canonicalized by
  /// `x64CanonicalCommonOptionalFeatures`.
  public static let avx10Closure: UInt64 = 1 << 2
  /// Evidence for the complete APX feature closure: the APX instruction
  /// bit and the XSAVE extended-register state component.
  public static let apxClosure: UInt64 = 1 << 3
  /// AVX10 vector-length machine evidence. These rows are intersected across
  /// CPUs but never encoded as TVISA feature names; they exist so disjoint
  /// per-CPU widths cannot leave the publication closure looking machine-wide.
  public static let avx10Vector128: UInt64 = 1 << 4
  public static let avx10Vector256: UInt64 = 1 << 5
  public static let avx10Vector512: UInt64 = 1 << 6
}

/// rv64 optional-feature positions whose evidence the boot loader can encode
/// as TVISA feature names. The other positions of
/// `RV64ProcessorAdmission.optionalFeatures` are machine-control facts with no
/// TVISA target feature name.
public enum RV64BootOptionalFeatureBit {
  public static let zkr: UInt64 = 1 << 2
  /// Evidence for the complete feature set `rv64.zvk` adds to `rv64.base`.
  public static let zvkClosure: UInt64 = 1 << 3
}

@inline(__always) private func featureBit(_ bits: UInt64, _ bit: UInt64) -> Bool {
  bits & bit != 0
}

private func baselineFeatureCount(_ machine: UInt16) -> Int {
  guard let definition = baselineCPUDefinition(machine) else { return 0 }
  return Int(definition.count)
}

private func addFeatureToEncodingShape(
  _ feature: StaticString, bytes: inout Int, count: inout Int
) {
  bytes += 2 + feature.utf8CodeUnitCount
  count += 1
}

private func aarch64FeatureEncodingShape(_ bits: UInt64) -> (bytes: Int, count: Int) {
  var bytes = baselineCPUFeatureSetByteCount(ElfMachine.aarch64)
  var count = baselineFeatureCount(ElfMachine.aarch64)
  if featureBit(bits, AArch64BootOptionalFeatureBit.aes) { addFeatureToEncodingShape("aes", bytes: &bytes, count: &count) }
  if featureBit(bits, AArch64BootOptionalFeatureBit.bf16) { addFeatureToEncodingShape("bf16", bytes: &bytes, count: &count) }
  if featureBit(bits, AArch64BootOptionalFeatureBit.fhm) { addFeatureToEncodingShape("fhm", bytes: &bytes, count: &count) }
  if featureBit(bits, 1 << 3) { addFeatureToEncodingShape("fpac", bytes: &bytes, count: &count) }
  if featureBit(bits, 1 << 2) { addFeatureToEncodingShape("gcs", bytes: &bytes, count: &count) }
  if featureBit(bits, AArch64BootOptionalFeatureBit.i8mm) { addFeatureToEncodingShape("i8mm", bytes: &bytes, count: &count) }
  if featureBit(bits, 1 << 0) { addFeatureToEncodingShape("mte", bytes: &bytes, count: &count) }
  if featureBit(bits, 1 << 1) { addFeatureToEncodingShape("mte3", bytes: &bytes, count: &count) }
  if featureBit(bits, AArch64BootOptionalFeatureBit.pmull) { addFeatureToEncodingShape("pmull", bytes: &bytes, count: &count) }
  if featureBit(bits, AArch64BootOptionalFeatureBit.rng) { addFeatureToEncodingShape("rng", bytes: &bytes, count: &count) }
  if featureBit(bits, AArch64BootOptionalFeatureBit.sha1) { addFeatureToEncodingShape("sha1", bytes: &bytes, count: &count) }
  if featureBit(bits, AArch64BootOptionalFeatureBit.sha2) { addFeatureToEncodingShape("sha2", bytes: &bytes, count: &count) }
  if featureBit(bits, AArch64BootOptionalFeatureBit.sha3) { addFeatureToEncodingShape("sha3", bytes: &bytes, count: &count) }
  if featureBit(bits, AArch64BootOptionalFeatureBit.sha512) { addFeatureToEncodingShape("sha512", bytes: &bytes, count: &count) }
  if featureBit(bits, 1 << 11) {
    addFeatureToEncodingShape("sme", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("sme2", bytes: &bytes, count: &count)
  }
  if featureBit(bits, 1 << 10) { addFeatureToEncodingShape("sve2", bytes: &bytes, count: &count) }
  return (bytes, count)
}

private func x64FeatureEncodingShape(_ bits: UInt64) -> (bytes: Int, count: Int) {
  var bytes = baselineCPUFeatureSetByteCount(ElfMachine.x64)
  var count = baselineFeatureCount(ElfMachine.x64)
  // The AVX10 evidence bit denotes its complete publication closure,
  // including the x64.v4 vector closure, even when a caller did not also
  // pass the redundant bit-0 evidence.
  let canonical = x64CanonicalCommonOptionalFeatures(bits)
  let avx512Publication = featureBit(canonical, X64BootOptionalFeatureBit.avx512Closure)
    || featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure)
  if featureBit(canonical, X64BootOptionalFeatureBit.amxClosure) {
    addFeatureToEncodingShape("amx_bf16", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("amx_int8", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("amx_tile", bytes: &bytes, count: &count)
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.apxClosure) {
    addFeatureToEncodingShape("apx_f", bytes: &bytes, count: &count)
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure) {
    addFeatureToEncodingShape("avx10_1", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("avx10_2", bytes: &bytes, count: &count)
  }
  if avx512Publication {
    addFeatureToEncodingShape("avx512bw", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("avx512cd", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("avx512dq", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("avx512f", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("avx512vl", bytes: &bytes, count: &count)
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure) {
    addFeatureToEncodingShape("avx512bf16", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("avx512bitalg", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("avx512fp16", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("avx512ifma", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("avx512vbmi", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("avx512vbmi2", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("avx512vnni", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("avx512vpopcntdq", bytes: &bytes, count: &count)
  }
  return (bytes, count)
}

private func rv64FeatureEncodingShape(_ bits: UInt64) -> (bytes: Int, count: Int) {
  var bytes = baselineCPUFeatureSetByteCount(ElfMachine.rv64)
  var count = baselineFeatureCount(ElfMachine.rv64)
  if featureBit(bits, RV64BootOptionalFeatureBit.zvkClosure) {
    addFeatureToEncodingShape("zacas", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("zbc", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("zfh", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("zvbc", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("zvfh", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("zvkg", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("zvkned", bytes: &bytes, count: &count)
    addFeatureToEncodingShape("zvknhb", bytes: &bytes, count: &count)
  }
  if featureBit(bits, RV64BootOptionalFeatureBit.zkr) { addFeatureToEncodingShape("zkr", bytes: &bytes, count: &count) }
  return (bytes, count)
}

/// Byte count of the canonical trusted CPU-feature encoding for a machine
/// whose admitted common optional-feature bits are `commonOptionalFeatures`.
/// Unknown machines have no encoding. Bits this tarboot does not know as
/// TVISA feature names are simply not encoded: omitting a feature is
/// conservative evidence and can only refuse, never admit, a target. On x64
/// the AVX10 vector-width rows are such machine evidence; the writer first
/// canonicalizes the machine-wide intersection so disjoint widths cannot
/// release the publication closure.
public func admittedCPUFeatureSetByteCount(
  machine: UInt16, commonOptionalFeatures: UInt64
) -> Int {
  switch machine {
  case ElfMachine.aarch64:
    return aarch64FeatureEncodingShape(commonOptionalFeatures).bytes
  case ElfMachine.rv64:
    return rv64FeatureEncodingShape(commonOptionalFeatures).bytes
  case ElfMachine.x64:
    return x64FeatureEncodingShape(commonOptionalFeatures).bytes
  default:
    return 0
  }
}

private func writeFeatureName(
  _ feature: StaticString, into output: UnsafeMutableRawBufferPointer, position: inout Int
) -> Bool {
  let length = feature.utf8CodeUnitCount
  guard length <= 0xffff, position + 2 + length <= output.count else { return false }
  output[position] = UInt8(truncatingIfNeeded: length)
  output[position + 1] = UInt8(truncatingIfNeeded: length >> 8)
  for i in 0..<length {
    output[position + 2 + i] = feature.utf8Start[i]
  }
  position += 2 + length
  return true
}

private func writeAArch64FeatureSequence(
  bits: UInt64, shape: (bytes: Int, count: Int),
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  output[0] = UInt8(truncatingIfNeeded: shape.count)
  output[1] = UInt8(truncatingIfNeeded: shape.count >> 8)
  var position = 2
  // Canonical TVISA order. The baseline names are those of aarch64.base;
  // each conditional name is inserted exactly where the sorted wire format
  // puts it. SME2 is one evidence bit for the architectural pair sme/sme2.
  if featureBit(bits, AArch64BootOptionalFeatureBit.aes) {
    guard writeFeatureName("aes", into: output, position: &position) else { return nil }
  }
  if featureBit(bits, AArch64BootOptionalFeatureBit.bf16) {
    guard writeFeatureName("bf16", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("bti", into: output, position: &position) else { return nil }
  guard writeFeatureName("crc", into: output, position: &position) else { return nil }
  guard writeFeatureName("dotprod", into: output, position: &position) else { return nil }
  guard writeFeatureName("fcma", into: output, position: &position) else { return nil }
  if featureBit(bits, AArch64BootOptionalFeatureBit.fhm) {
    guard writeFeatureName("fhm", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("flagm", into: output, position: &position) else { return nil }
  guard writeFeatureName("flagm2", into: output, position: &position) else { return nil }
  guard writeFeatureName("fp16", into: output, position: &position) else { return nil }
  if featureBit(bits, 1 << 3) {
    guard writeFeatureName("fpac", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("frintts", into: output, position: &position) else { return nil }
  if featureBit(bits, 1 << 2) {
    guard writeFeatureName("gcs", into: output, position: &position) else { return nil }
  }
  if featureBit(bits, AArch64BootOptionalFeatureBit.i8mm) {
    guard writeFeatureName("i8mm", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("jscvt", into: output, position: &position) else { return nil }
  guard writeFeatureName("lse", into: output, position: &position) else { return nil }
  guard writeFeatureName("lse2", into: output, position: &position) else { return nil }
  if featureBit(bits, 1 << 0) {
    guard writeFeatureName("mte", into: output, position: &position) else { return nil }
  }
  if featureBit(bits, 1 << 1) {
    guard writeFeatureName("mte3", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("pauth", into: output, position: &position) else { return nil }
  if featureBit(bits, AArch64BootOptionalFeatureBit.pmull) {
    guard writeFeatureName("pmull", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("rcpc", into: output, position: &position) else { return nil }
  guard writeFeatureName("rcpc2", into: output, position: &position) else { return nil }
  guard writeFeatureName("rdm", into: output, position: &position) else { return nil }
  if featureBit(bits, AArch64BootOptionalFeatureBit.rng) {
    guard writeFeatureName("rng", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("sb", into: output, position: &position) else { return nil }
  if featureBit(bits, AArch64BootOptionalFeatureBit.sha1) {
    guard writeFeatureName("sha1", into: output, position: &position) else { return nil }
  }
  if featureBit(bits, AArch64BootOptionalFeatureBit.sha2) {
    guard writeFeatureName("sha2", into: output, position: &position) else { return nil }
  }
  if featureBit(bits, AArch64BootOptionalFeatureBit.sha3) {
    guard writeFeatureName("sha3", into: output, position: &position) else { return nil }
  }
  if featureBit(bits, AArch64BootOptionalFeatureBit.sha512) {
    guard writeFeatureName("sha512", into: output, position: &position) else { return nil }
  }
  if featureBit(bits, 1 << 11) {
    guard writeFeatureName("sme", into: output, position: &position) else { return nil }
  }
  if featureBit(bits, 1 << 11) {
    guard writeFeatureName("sme2", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("ssbs", into: output, position: &position) else { return nil }
  if featureBit(bits, 1 << 10) {
    guard writeFeatureName("sve2", into: output, position: &position) else { return nil }
  }
  guard position == shape.bytes else { return nil }
  return position
}

private func writeX64FeatureSequence(
  bits: UInt64, shape: (bytes: Int, count: Int),
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  output[0] = UInt8(truncatingIfNeeded: shape.count)
  output[1] = UInt8(truncatingIfNeeded: shape.count >> 8)
  var position = 2
  let canonical = x64CanonicalCommonOptionalFeatures(bits)
  let avx512Publication = featureBit(canonical, X64BootOptionalFeatureBit.avx512Closure)
    || featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure)
  // Canonical TVISA order: the x64.v3 names, with the APX, AMX, AVX10
  // and AVX-512 publication features inserted exactly where the sorted
  // wire format puts them.
  guard writeFeatureName("aes", into: output, position: &position) else { return nil }
  if featureBit(canonical, X64BootOptionalFeatureBit.amxClosure) {
    guard writeFeatureName("amx_bf16", into: output, position: &position) else { return nil }
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.amxClosure) {
    guard writeFeatureName("amx_int8", into: output, position: &position) else { return nil }
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.amxClosure) {
    guard writeFeatureName("amx_tile", into: output, position: &position) else { return nil }
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.apxClosure) {
    guard writeFeatureName("apx_f", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("avx", into: output, position: &position) else { return nil }
  if featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure) {
    guard writeFeatureName("avx10_1", into: output, position: &position) else { return nil }
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure) {
    guard writeFeatureName("avx10_2", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("avx2", into: output, position: &position) else { return nil }
  if featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure) {
    guard writeFeatureName("avx512bf16", into: output, position: &position) else { return nil }
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure) {
    guard writeFeatureName("avx512bitalg", into: output, position: &position) else { return nil }
  }
  if avx512Publication {
    guard writeFeatureName("avx512bw", into: output, position: &position) else { return nil }
  }
  if avx512Publication {
    guard writeFeatureName("avx512cd", into: output, position: &position) else { return nil }
  }
  if avx512Publication {
    guard writeFeatureName("avx512dq", into: output, position: &position) else { return nil }
  }
  if avx512Publication {
    guard writeFeatureName("avx512f", into: output, position: &position) else { return nil }
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure) {
    guard writeFeatureName("avx512fp16", into: output, position: &position) else { return nil }
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure) {
    guard writeFeatureName("avx512ifma", into: output, position: &position) else { return nil }
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure) {
    guard writeFeatureName("avx512vbmi", into: output, position: &position) else { return nil }
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure) {
    guard writeFeatureName("avx512vbmi2", into: output, position: &position) else { return nil }
  }
  if avx512Publication {
    guard writeFeatureName("avx512vl", into: output, position: &position) else { return nil }
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure) {
    guard writeFeatureName("avx512vnni", into: output, position: &position) else { return nil }
  }
  if featureBit(canonical, X64BootOptionalFeatureBit.avx10Closure) {
    guard writeFeatureName("avx512vpopcntdq", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("bmi1", into: output, position: &position) else { return nil }
  guard writeFeatureName("bmi2", into: output, position: &position) else { return nil }
  guard writeFeatureName("cx16", into: output, position: &position) else { return nil }
  guard writeFeatureName("erms", into: output, position: &position) else { return nil }
  guard writeFeatureName("f16c", into: output, position: &position) else { return nil }
  guard writeFeatureName("fma", into: output, position: &position) else { return nil }
  guard writeFeatureName("ibt", into: output, position: &position) else { return nil }
  guard writeFeatureName("lahf_sahf", into: output, position: &position) else { return nil }
  guard writeFeatureName("lzcnt", into: output, position: &position) else { return nil }
  guard writeFeatureName("movbe", into: output, position: &position) else { return nil }
  guard writeFeatureName("pclmul", into: output, position: &position) else { return nil }
  guard writeFeatureName("popcnt", into: output, position: &position) else { return nil }
  guard writeFeatureName("rdrand", into: output, position: &position) else { return nil }
  guard writeFeatureName("rdseed", into: output, position: &position) else { return nil }
  guard writeFeatureName("shstk", into: output, position: &position) else { return nil }
  guard writeFeatureName("sse3", into: output, position: &position) else { return nil }
  guard writeFeatureName("sse4_1", into: output, position: &position) else { return nil }
  guard writeFeatureName("sse4_2", into: output, position: &position) else { return nil }
  guard writeFeatureName("ssse3", into: output, position: &position) else { return nil }
  guard writeFeatureName("vaes", into: output, position: &position) else { return nil }
  guard writeFeatureName("vpclmulqdq", into: output, position: &position) else { return nil }
  guard writeFeatureName("xsave", into: output, position: &position) else { return nil }
  guard position == shape.bytes else { return nil }
  return position
}

private func writeRV64FeatureSequence(
  bits: UInt64, shape: (bytes: Int, count: Int),
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  output[0] = UInt8(truncatingIfNeeded: shape.count)
  output[1] = UInt8(truncatingIfNeeded: shape.count >> 8)
  var position = 2
  guard writeFeatureName("supm", into: output, position: &position) else { return nil }
  guard writeFeatureName("v", into: output, position: &position) else { return nil }
  if featureBit(bits, RV64BootOptionalFeatureBit.zvkClosure) {
    guard writeFeatureName("zacas", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("zawrs", into: output, position: &position) else { return nil }
  guard writeFeatureName("zba", into: output, position: &position) else { return nil }
  guard writeFeatureName("zbb", into: output, position: &position) else { return nil }
  if featureBit(bits, RV64BootOptionalFeatureBit.zvkClosure) {
    guard writeFeatureName("zbc", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("zbs", into: output, position: &position) else { return nil }
  guard writeFeatureName("zcb", into: output, position: &position) else { return nil }
  guard writeFeatureName("zcmop", into: output, position: &position) else { return nil }
  guard writeFeatureName("zfa", into: output, position: &position) else { return nil }
  if featureBit(bits, RV64BootOptionalFeatureBit.zvkClosure) {
    guard writeFeatureName("zfh", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("zfhmin", into: output, position: &position) else { return nil }
  guard writeFeatureName("zicbom", into: output, position: &position) else { return nil }
  guard writeFeatureName("zicbop", into: output, position: &position) else { return nil }
  guard writeFeatureName("zicboz", into: output, position: &position) else { return nil }
  guard writeFeatureName("zicfilp", into: output, position: &position) else { return nil }
  guard writeFeatureName("zicfiss", into: output, position: &position) else { return nil }
  guard writeFeatureName("zicond", into: output, position: &position) else { return nil }
  guard writeFeatureName("zihintntl", into: output, position: &position) else { return nil }
  guard writeFeatureName("zihintpause", into: output, position: &position) else { return nil }
  guard writeFeatureName("zimop", into: output, position: &position) else { return nil }
  if featureBit(bits, RV64BootOptionalFeatureBit.zkr) {
    guard writeFeatureName("zkr", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("zvbb", into: output, position: &position) else { return nil }
  if featureBit(bits, RV64BootOptionalFeatureBit.zvkClosure) {
    guard writeFeatureName("zvbc", into: output, position: &position) else { return nil }
  }
  if featureBit(bits, RV64BootOptionalFeatureBit.zvkClosure) {
    guard writeFeatureName("zvfh", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("zvfhmin", into: output, position: &position) else { return nil }
  if featureBit(bits, RV64BootOptionalFeatureBit.zvkClosure) {
    guard writeFeatureName("zvkg", into: output, position: &position) else { return nil }
  }
  if featureBit(bits, RV64BootOptionalFeatureBit.zvkClosure) {
    guard writeFeatureName("zvkned", into: output, position: &position) else { return nil }
  }
  if featureBit(bits, RV64BootOptionalFeatureBit.zvkClosure) {
    guard writeFeatureName("zvknhb", into: output, position: &position) else { return nil }
  }
  guard writeFeatureName("zvkt", into: output, position: &position) else { return nil }
  guard position == shape.bytes else { return nil }
  return position
}

/// Write the canonical trusted CPU-feature set established by boot-time
/// processor admission. The input bits must be the intersection in
/// `PlatformAdmission.commonOptionalFeatures`, so a heterogeneous machine
/// reports only what every core has. x64 input is canonicalized with
/// `x64CanonicalCommonOptionalFeatures`, so callers do not duplicate the
/// vector-width rule. This is an encoding primitive only; it establishes no
/// CPU support itself. The output is strictly sorted wire
/// format and includes baseline features because the admission token exists
/// only after every core passed its architecture's mandatory evidence.
/// Nothing is written when the output is too small or its extent wraps.
public func writeAdmittedCPUFeatureSet(
  machine: UInt16, commonOptionalFeatures bits: UInt64,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  let shape: (bytes: Int, count: Int)
  switch machine {
  case ElfMachine.aarch64:
    shape = aarch64FeatureEncodingShape(bits)
  case ElfMachine.rv64:
    shape = rv64FeatureEncodingShape(bits)
  case ElfMachine.x64:
    shape = x64FeatureEncodingShape(bits)
  default:
    return nil
  }
  guard output.count >= shape.bytes,
    relocationExtent(UnsafeRawPointer(output.baseAddress), shape.bytes) != nil
  else { return nil }
  switch machine {
  case ElfMachine.aarch64:
    return writeAArch64FeatureSequence(bits: bits, shape: shape, into: output)
  case ElfMachine.rv64:
    return writeRV64FeatureSequence(bits: bits, shape: shape, into: output)
  case ElfMachine.x64:
    return writeX64FeatureSequence(bits: bits, shape: shape, into: output)
  default:
    return nil
  }
}
