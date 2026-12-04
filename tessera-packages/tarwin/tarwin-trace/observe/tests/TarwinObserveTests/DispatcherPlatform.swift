import TarwinProbe
import TarwinProbeEntries
import TarwinObserve
import TarwinObserveEntries
import Testing

// Host-test architecture port: no helper runs in these tests, so there is no
// current frame. The symbol lets the host link the entries module exactly as
// a kernel port would.
@_cdecl("tarwin_probe_current_frame")
func observeTestCurrentFrame() -> UnsafeMutableRawPointer? { nil }

private final class DispatcherPlatform: KernelProbeDispatcherPlatform, @unchecked Sendable {
  let storage: UnsafeMutableRawBufferPointer
  let dispatcherStorage: UnsafeMutablePointer<ProbeDispatcher>
  let cpu: UInt64

  init?(cpus: UInt64, cpu: UInt64 = 0) {
    guard cpu < cpus, let bytes = ProbeDispatcher.storageBytes(cpus: cpus) else { return nil }
    storage = .allocate(byteCount: Int(bytes), alignment: 16)
    dispatcherStorage = .allocate(capacity: 1)
    guard let dispatcher = ProbeDispatcher(storage: storage, cpus: cpus) else {
      storage.deallocate()
      dispatcherStorage.deallocate()
      return nil
    }
    dispatcherStorage.initialize(to: dispatcher)
    self.cpu = cpu
  }

  deinit {
    storage.deallocate()
    dispatcherStorage.deallocate()
  }

  var probeDispatcher: UnsafePointer<ProbeDispatcher> { UnsafePointer(dispatcherStorage) }
  func probeCPU() -> UInt64 { cpu }
  func monotonicNanos() -> UInt64 { 1 }
  func retiredInstructions() -> UInt64 { 0 }
}

@Test func dispatcherPlatformForwardsObserverHitsToTheBootDispatcher() throws {
  let platform = try #require(DispatcherPlatform(cpus: 1))
  let empty = UnsafeBufferPointer<ProbeMapBinding>(start: nil, count: 0)
  let loaded = UnsafeMutablePointer<ProbeLoadedImage>.allocate(capacity: 1)
  defer { loaded.deallocate() }
  loaded.initialize(
    to: try #require(
      ProbeLoadedImage(
        entry: 0x1000, textBase: 0x1000, textBytes: 0x100, hook: .scheduler, maps: empty)))
  let image = ProbeDispatcher.image(UnsafePointer(loaded))

  // A context of another hook family is rejected before the trampoline or
  // the image's entry address is used. This exercises the protocol's real
  // forwarding path without executing host machine code as a probe.
  let wrongHook = ProbeContext.systemCallEntry(number: 1) { _ in 0 }
  #expect(
    platform.enterProbe(image: image, context: wrongHook, packet: .none)
      == ProbeNativeVerdict.failed)
  #expect(
    platform.enterProbe(image: 0, context: wrongHook, packet: .none)
      == ProbeNativeVerdict.failed)
}
