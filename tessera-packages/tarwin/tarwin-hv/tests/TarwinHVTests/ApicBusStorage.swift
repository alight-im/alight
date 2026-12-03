import TarwinHV

extension X64ApicBus {
  /// A bus over storage the test process keeps for its lifetime, the way a
  /// machine object keeps it for the machine's.
  init?(identifiers: [UInt32], running: [Bool]) {
    guard identifiers.count == running.count else { return nil }
    let bytes = Self.storageBytes(cpus: identifiers.count)
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: max(bytes, 1), alignment: Self.storageAlignment)
    guard
      let bus = unsafe X64ApicBus(
        storage: storage, cpus: identifiers.count, identifier: { identifiers[$0] },
        running: { running[$0] })
    else {
      storage.deallocate()
      return nil
    }
    self = bus
  }

  var startupWaits: [Bool] { (0..<count).map { waitingForStartup[$0] } }
}
