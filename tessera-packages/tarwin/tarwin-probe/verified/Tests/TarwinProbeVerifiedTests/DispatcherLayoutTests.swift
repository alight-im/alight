import TarwinProbe
import TarwinProbeEntries
import TarwinProbeVerified
import Testing

@Test func dispatcherLayoutSizesExactPerCPUBootMemory() throws {
  #expect(ProbeDispatcherStorageLayout(cpus: 0) == nil)
  #expect(ProbeDispatcherStorageLayout(cpus: 4097) == nil)
  let layout = try #require(ProbeDispatcherStorageLayout(cpus: 2))
  let dispatcherBytes = try #require(ProbeDispatcher.storageBytes(cpus: 2))
  #expect(UInt64(layout.backingBytes) == dispatcherBytes)
  #expect(layout.totalBytes % 4096 == 0)
  #expect(layout.totalBytes >= layout.backingBytes)
  #expect(layout.totalBytes - layout.backingBytes < 4096)

  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { storage.deallocate() }
  #expect(layout.valid(storage: storage))
  let backing = try #require(layout.backing(in: storage))
  #expect(backing.count == layout.backingBytes)
  #expect(backing.baseAddress == storage.baseAddress)
  #expect(!layout.valid(storage: UnsafeMutableRawBufferPointer(
    start: storage.baseAddress!.advanced(by: 1), count: layout.totalBytes)))
  #expect(!layout.valid(storage: UnsafeMutableRawBufferPointer(
    start: storage.baseAddress, count: layout.totalBytes - 1)))
}

@Test func dispatcherLayoutInstallsOnlyDisjointDispatcherAndPreservesExecutionBoundary() throws {
  let layout = try #require(ProbeDispatcherStorageLayout(cpus: 2))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { storage.deallocate() }

  // Object storage inside the dispatcher backing would be overwritten or
  // aliased by per-CPU hit state, so installation must reject it.
  let inside = storage.baseAddress!.assumingMemoryBound(to: ProbeDispatcher.self)
  #expect(layout.install(storage: storage, dispatcherAt: inside) == nil)
  if layout.totalBytes - layout.backingBytes >= MemoryLayout<ProbeDispatcher>.size {
    let padding = (storage.baseAddress! + layout.backingBytes)
      .assumingMemoryBound(to: ProbeDispatcher.self)
    #expect(layout.install(storage: storage, dispatcherAt: padding) == nil)
  }

  let paddingBytes = try #require(layout.padding(in: storage))
  #expect(paddingBytes.count == layout.totalBytes - layout.backingBytes)
  #expect(paddingBytes.baseAddress == storage.baseAddress?.advanced(by: layout.backingBytes))
  paddingBytes.initializeMemory(as: UInt8.self, repeating: 0xa5)

  let outside = UnsafeMutablePointer<ProbeDispatcher>.allocate(capacity: 1)
  defer { outside.deallocate() }
  let dispatcher = try #require(layout.install(storage: storage, dispatcherAt: outside))
  #expect(paddingBytes.allSatisfy { $0 == 0xa5 })
  #expect(dispatcher == outside)
  defer { outside.deinitialize(count: 1) }

  let installedCPUs = dispatcher.pointee.cpus
  let frame0 = dispatcher.pointee.currentFrame(cpu: 0)
  let frame1 = dispatcher.pointee.currentFrame(cpu: 1)
  let frame2 = dispatcher.pointee.currentFrame(cpu: 2)
  let initialResume = dispatcher.pointee.trapResume(programCounter: 0x1000, cpu: 0)
  #expect(installedCPUs == 2)
  #expect(frame0 == nil)
  #expect(frame1 == nil)
  #expect(frame2 == nil)
  #expect(initialResume == nil)

  // A wrong-family context is refused before control reaches the machine
  // entry. This exercises the installed dispatcher's entry boundary without
  // executing arbitrary bytes on the host.
  let text = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
  defer { text.deallocate() }
  let textBase = UInt64(UInt(bitPattern: text.baseAddress!))
  let emptyMaps = UnsafeBufferPointer<ProbeMapBinding>(start: nil, count: 0)
  let loadedStorage = UnsafeMutablePointer<ProbeLoadedImage>.allocate(capacity: 1)
  defer { loadedStorage.deallocate() }
  let loaded = try #require(ProbeLoadedImage(
    entry: textBase, textBase: textBase, textBytes: 16, hook: .tracepoint, maps: emptyMaps))
  loadedStorage.initialize(to: loaded)
  defer { loadedStorage.deinitialize(count: 1) }
  let image = ProbeDispatcher.image(UnsafePointer(loadedStorage))
  let context = ProbeContext.audit(
    .handleCreation, process: 1, object: 2, right: 4, result: 0)
  let wrongFamilyVerdict = dispatcher.pointee.enter(image: image, cpu: 0, context: context)
  let frameAfterWrongFamily = dispatcher.pointee.currentFrame(cpu: 0)
  #expect(wrongFamilyVerdict == ProbeNativeVerdict.failed)
  #expect(frameAfterWrongFamily == nil)
}
