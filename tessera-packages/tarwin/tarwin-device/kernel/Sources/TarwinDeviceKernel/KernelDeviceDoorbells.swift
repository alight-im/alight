import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinObject
import TarwinSyscall

extension DeviceCallMachine where Doorbells == NoDeviceDoorbells {
  @_semantics("tarwin.context.any")
  public func doorbells() -> NoDeviceDoorbells { NoDeviceDoorbells() }
}

extension KernelDeviceContext: DoorbellCallContext {
  /// `MmioRange.grantDoorbell` (Tarwin §22.3): the calling driver gives a
  /// client process a write-only, uncached, never-executable mapping of one
  /// page it designated as a doorbell. The client's handle only names it.
  /// The grant is recorded by the device space and removed when the
  /// driver's slot is revoked.
  // Invariant: `devices` and the process state are the pinned storage the
  // initializers were promised; each pinned header is referenced until its
  // grant is dropped.
  public mutating func withLockedCaller(_ query: DoorbellGrantQuery) -> CallResult {
    let devices = unsafe self.devices
    let machine = calls.machine
    let owner = unsafe calls.process.pointee.koid
    switch pin({ _, reader in query.pinRange(reader) }) {
    case .invalidHandle: return failure(2)
    case .wrongType: return failure(3)
    case .accessDenied: return failure(4)
    case .found(let range):
      let result: CallResult
      switch pin({ _, reader in query.pinClient(reader) }) {
      case .invalidHandle: result = failure(2)
      case .wrongType: result = failure(3)
      case .accessDenied: result = failure(4)
      case .found(let client):
        var hardware = machine.doorbells()
        switch unsafe devices.pointee.grantDoorbell(
          range: range.header, owner: owner, client: client.header, offset: query.pageOffset,
          pageBytes: machine.registerPageBytes, hardware: &hardware)
        {
        case .granted: result = CallResult()
        case .unsupported: result = failure(10)
        case .lost: result = failure(70)
        case .denied, .notDesignated: result = failure(4)
        case .busy: result = failure(22)
        case .exhausted: result = failure(30)
        case .refused: result = failure(23)
        }
        unsafe client.drop { unsafe release($0) }
      }
      unsafe range.drop { unsafe release($0) }
      return result
    }
  }
}
