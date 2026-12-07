// One concrete use of `KernelImageTrust`'s judgement, compiled only by
// `check-loader-core-embedded.sh`. The judgement is generic over where its
// workspace comes from, and Embedded Swift checks a generic body for
// allocation only where it is specialized.

struct KernelImageTrustProbeMemory: ImageJudgementMemory {
  var block: UnsafeMutableRawBufferPointer

  mutating func allocate(byteCount: Int) -> UnsafeMutableRawBufferPointer? {
    byteCount <= block.count ? block : nil
  }
  mutating func free(_ memory: UnsafeMutableRawBufferPointer) {}
}

@_cdecl("tarwin_loader_probe_kernel_image_trust")
func kernelImageTrustProbe(
  _ rawTrust: UnsafeMutableRawPointer, _ rawCatalog: UnsafeMutableRawPointer,
  _ rawMemory: UnsafeMutableRawPointer, _ file: UnsafeRawPointer, _ count: Int
) -> Int {
  let trust = rawTrust.assumingMemoryBound(to: KernelImageTrust.self)
  let catalog = rawCatalog.assumingMemoryBound(to: ImageCatalog.self)
  let memory = rawMemory.assumingMemoryBound(to: KernelImageTrustProbeMemory.self)
  let bytes = UnsafeRawBufferPointer(start: file, count: count)
  var total = 0
  if case .changed = trust.pointee.setTime(Int64(count), advancing: &catalog.pointee) { total += 1 }
  if case .changed = trust.pointee.setDeveloperMode(true, advancing: &catalog.pointee) { total += 1 }
  if case .changed = trust.pointee.install(revocations: bytes, advancing: &catalog.pointee) {
    total += 1
  }
  if case .enrolled = trust.pointee.enroll(root: bytes, as: .developer, advancing: &catalog.pointee) {
    total += 1
  }
  if case .enrolled = trust.pointee.enrollPinnedRoot(
    root: bytes, as: .developer, copyingWith: &memory.pointee, advancing: &catalog.pointee)
  {
    total += 1
  }
  if case .changed = trust.pointee.withdraw(root: bytes, advancing: &catalog.pointee, memory: &memory.pointee) { total += 1 }
  if case .admitted? = trust.pointee.judgeShared(
    bytes, finalization: nil, memory: &memory.pointee)
  { total += 1 }
  if case .admitted? = trust.pointee.judgeExecutable(
    bytes, processVScale: 1, finalization: nil, memory: &memory.pointee)
  { total += 1 }
  return total
}
