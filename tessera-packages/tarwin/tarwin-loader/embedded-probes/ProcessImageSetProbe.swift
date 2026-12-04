// One concrete use of `ProcessImageSet`, compiled only by
// `check-loader-core-embedded.sh`. The set is generic over its installer, and
// Embedded Swift checks a generic body for allocation only where it is
// specialized; without this the gate would pass over `load`,
// `nextInitializer` and `unloadAll` unchecked.

struct ProcessImageSetProbeInstaller: ProcessImageInstaller {
  typealias Image = Int
  var storage: UnsafeMutableBufferPointer<UInt64>
  var records: ProcessImageRecords
  var installed: ProcessImageInstalled?

  mutating func open(module: UnsafeRawBufferPointer) -> ProcessImageOpen<Int> {
    .opened(module.count, records)
  }
  mutating func importAddresses(of image: Int) -> UnsafeMutableBufferPointer<UInt64>? { storage }
  mutating func install(_ image: Int, imports: UnsafeBufferPointer<UInt64>)
    -> ProcessImageInstalled?
  { installed }
  mutating func finishLoad(context: ImageInitializerContext) -> Bool { true }
  mutating func remove(_ image: Int) {}
  mutating func close(_ image: Int) {}
}

@_cdecl("tarwin_loader_probe_process_image_set")
func processImageSetProbe(_ rawSet: UnsafeMutableRawPointer, _ rawInstaller: UnsafeMutableRawPointer)
  -> Int
{
  let set = rawSet.assumingMemoryBound(to: ProcessImageSet<ProcessImageSetProbeInstaller>.self)
  let installer = rawInstaller.assumingMemoryBound(to: ProcessImageSetProbeInstaller.self)
  var total = 0
  let load = set.pointee.load(
    1, records: installer.pointee.records, context: .processMainThread,
    installer: &installer.pointee)
  if case .loaded(_, let count) = load { total = count }
  if case .run(let initializer) = set.pointee.nextInitializer(on: .processMainThread) {
    total += initializer.image
  }
  // The first-user-thread gate is part of the same concrete specialization:
  // it consumes the set's initializer completion, system-call registration
  // and load bias without allocation or a host runtime service.
  let entryImage = InspectedImage(
    entry: 0, notes: ImageNotes(), programHeaders: 0..<0, loaderRecords: nil)
  if case .admitted(let entry) = set.pointee.admitInitialProcessEntry(
    executable: 0, image: entryImage,
    file: UnsafeRawBufferPointer(start: nil, count: 0), machine: 0,
    finalProtections: UnsafeBufferPointer<UInt8>(start: nil, count: 0), bootstrapChannel: 0)
  { total += Int(truncatingIfNeeded: entry.pc) }
  set.pointee.unloadAll(installer: &installer.pointee)
  return total
}
