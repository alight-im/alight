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
