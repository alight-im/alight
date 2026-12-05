import TarwinMM

extension KernelMemorySpace {
  /// Resolve a user page fault, waiting through the kernel's pressure thread
  /// when resolution needs a frame and none is free (Tarwin sections 13.5 and
  /// 14.5). The memory lock is never held while the faulting thread sleeps:
  /// each attempt ends before the thread queues for reclamation, and the
  /// pressure thread can therefore take the lock, reclaim or jetsam, and wake
  /// the waiter. A fault whose backing cannot be supplied for another reason
  /// keeps the ordinary exception outcome; only `.waitForMemory` waits.
  ///
  /// `pressure` is the kernel's pinned pressure state and `host` the machine
  /// the wait uses. When reclamation is exhausted, or the thread is being
  /// terminated, the fault is unresolved and becomes the section 13.5
  /// backing-failure exception (or a copy routine's fixup).
  @_semantics("tarwin.context.sleepable")
  public func pageFaultWaitingForMemory<T: KernelAddressTranslations, Host: MemoryPressureHost>(
    _ fault: PageFault, in map: UInt64, translations: T,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>, host: Host,
    fileReadAhead: FileReadAheadContext? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> PageFaultDisposition where Host.MemoryLock == Lock {
    var waiting = unsafe KernelReclamationWait(pressure: pressure, host: host)
    while true {
      let mark = waiting.reclamationMark()
      let result = pageFault(
        fault, in: map, translations: translations, fileReadAhead: fileReadAhead,
        invalidateDevice: invalidateDevice)
      guard result == .waitForMemory else { return result }
      let ticket = waiting.requestReclamation(since: mark)
      switch waiting.waitForReclamation(ticket) {
      case .freed:
        continue
      case .nothingToFree, .interrupted:
        let failure = PageFaultException(kind: .backingFailure, address: fault.address)
        return fault.origin == .user ? .exception(failure) : .copyFault(failure)
      }
    }
  }

  /// Service a device page request with the same reclamation wait a
  /// processor fault uses (Tarwin sections 13.5, 13.12 and 14.5). The
  /// device context publishes nothing while backing restoration needs a
  /// frame and none is free: the servicing thread waits outside the memory
  /// lock, the pressure thread reclaims, and the request is retried as a
  /// fresh fault against current backing state. When reclamation is
  /// exhausted the answer is the same exception the unwaiting service
  /// returns; nil still means the caller is not a thread that may sleep.
  @_semantics("tarwin.context.sleepable")
  public func serviceDeviceFaultWaitingForMemory<T: KernelAddressTranslations, Host: MemoryPressureHost>(
    _ request: DevicePageRequest, translations: T,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>, host: Host,
    fileReadAhead: FileReadAheadContext? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> ObjectFaultResolution? where Host.MemoryLock == Lock {
    var waiting = unsafe KernelReclamationWait(pressure: pressure, host: host)
    while true {
      let mark = waiting.reclamationMark()
      guard let attempt = serviceDeviceFaultAttempt(
        request, translations: translations, fileReadAhead: fileReadAhead,
        invalidateDevice: invalidateDevice)
      else { return nil }
      guard attempt.waitForMemory else { return attempt.resolution }
      let ticket = waiting.requestReclamation(since: mark)
      switch waiting.waitForReclamation(ticket) {
      case .freed:
        continue
      case .nothingToFree, .interrupted:
        return .exception
      }
    }
  }
}
