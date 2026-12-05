import TarwinSecurity

// Concrete uses of protected code-signing page-in, compiled only by
// `check-loader-core-embedded.sh`. Both generic forms are specialized here:
// direct record access with caller-supplied interrupt/alias closures, and the
// code-signing table over a concrete protected-page implementation.

struct ProtectedCodeSigningProbePages: ProtectedRecordPages {
  typealias InterruptState = UInt64

  var words: UnsafeMutableBufferPointer<UInt64>

  func load(_ index: Int) -> UInt64 {
    guard index >= 0, index < words.count else { return 0 }
    return words[index]
  }

  func maskInterrupts() -> UInt64 { 0 }

  func openAlias(forWord index: Int) -> Bool {
    index >= 0 && index < words.count
  }

  func store(_ index: Int, _ value: UInt64) -> Bool {
    guard index >= 0, index < words.count else { return false }
    words[index] = value
    return true
  }

  func closeAlias() -> Bool { true }

  func unmaskInterrupts(_ state: UInt64) {}
}

@_cdecl("tarwin_loader_probe_protected_code_signing")
func protectedCodeSigningProbe(
  _ rawSegment: UnsafeMutableRawPointer,
  _ rawTable: UnsafeMutableRawPointer,
  _ rawWriter: UnsafeMutableRawPointer,
  _ rawPages: UnsafeMutableRawPointer,
  _ frame: UnsafeMutableRawPointer,
  _ frameCount: Int,
  _ witnesses: UnsafeRawPointer,
  _ witnessCount: Int
) -> Int {
  let segment = rawSegment.assumingMemoryBound(to: NativeExecutableSegment.self)
  let table = rawTable.assumingMemoryBound(to: ProtectedCodeSigningTable.self)
  let writer = rawWriter.assumingMemoryBound(to: GatedWriter.self)
  let pages = rawPages.assumingMemoryBound(to: ProtectedCodeSigningProbePages.self)
  let frameBytes = UnsafeMutableBufferPointer(
    start: frame.assumingMemoryBound(to: UInt8.self), count: frameCount)
  let witnessBytes = UnsafeBufferPointer(
    start: witnesses.assumingMemoryBound(to: UInt8.self), count: witnessCount)
  var completed = 0

  let direct = segment.pointee.prepareProtected(
    pageRVA: segment.pointee.rva, frame: frameBytes, witnesses: witnessBytes,
    generation: 0, writer: &writer.pointee,
    load: { _ in 0 },
    maskInterrupts: { UInt64(0) },
    openAlias: { true },
    store: { _, _ in true },
    closeAlias: { true },
    unmaskInterrupts: { _ in })
  if direct == .notExecutable { completed += 1 }

  if case .named(let reference) = table.pointee.name(
    image: segment.pointee, train: 1, writer: &writer.pointee, pages: pages.pointee)
  {
    completed += 1
    if table.pointee.markExecutable(reference, writer: &writer.pointee, pages: pages.pointee)
      == .written
    {
      completed += 1
    }
    let paged = segment.pointee.prepareProtected(
      pageRVA: segment.pointee.rva, frame: frameBytes, witnesses: witnessBytes,
      reference: reference, table: table.pointee,
      writer: &writer.pointee, pages: pages.pointee)
    if paged == .notExecutable { completed += 1 }
    if table.pointee.unload(reference, writer: &writer.pointee, pages: pages.pointee)
      == .written
    {
      completed += 1
    }
  }
  return completed
}
