import TarwinDiagnosticsKernel
import TarwinTrace

/// A pinned test log and its backing storage as one move-only fixture. The
/// storage must not be released while the log can still write through it, and
/// a tuple cannot carry the noncopyable log value, so the fixture owns both
/// halves for one test.
struct DiagnosticsLogFixture: ~Copyable {
  var log: KernelDiagnosticsLog
  let storage: UnsafeMutableRawBufferPointer

  init(capacity: UInt64 = 64) {
    let bytes = KernelDiagnosticsLog.storageBytes(capacity: capacity)!
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    self.storage = storage
    log = KernelDiagnosticsLog(
      storage: storage, capacity: capacity, filter: KernelLogFilter(defaultLevel: .trace))!
  }

  deinit {
    storage.deallocate()
  }
}
