import TarwinMM
import TarwinMMVirt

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
  /// backing-failure exception (or a copy routine's fixup). An explicit
  /// `preferredNode` is carried unchanged through every retry; without one,
  /// each retry derives first-touch placement from the machine processor the
  /// faulting thread is then executing on, so a migration while it slept does
  /// not pin later backing allocation to the old processor's node.
  @_semantics("tarwin.context.sleepable")
  public func pageFaultWaitingForMemory<T: KernelAddressTranslations, Host: MemoryPressureHost>(
    _ fault: PageFault, in map: UInt64, translations: T,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>, host: Host,
    fileReadAhead: FileReadAheadContext? = nil, preferredNode: Int? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> PageFaultDisposition where Host.MemoryLock == Lock {
    var waiting = unsafe KernelReclamationWait(pressure: pressure, host: host)  // Invariant: the pressure and host storage is composition-pinned for the kernel lifetime, so the wait machine borrows live state.
    while true {
      let mark = waiting.reclamationMark()
      let result = pageFault(
        fault, in: map, translations: translations, fileReadAhead: fileReadAhead,
        preferredNode: preferredNode, firstTouchCPU: host.currentCPU(),
        invalidateDevice: invalidateDevice)
      // Every fault attempt is a serialized memory-mutation edge: backing
      // allocation, restoration, copy-on-write separation and table-backed
      // publication may all have crossed a pressure boundary even when the
      // attempt succeeded. The observation itself is serialized with memory
      // ownership, so success cannot outrun the section 13.10 kick.
      _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: pressure is the composition-pinned pressure object, alive for the kernel lifetime; observation takes the memory lock after the attempt has released it.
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
    var waiting = unsafe KernelReclamationWait(pressure: pressure, host: host)  // Invariant: the pressure and host storage is composition-pinned for the kernel lifetime, so the wait machine borrows live state.
    while true {
      let mark = waiting.reclamationMark()
      guard let attempt = serviceDeviceFaultAttempt(
        request, translations: translations, fileReadAhead: fileReadAhead,
        invalidateDevice: invalidateDevice)
      else { return nil }
      _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: pressure is composition-pinned for the kernel lifetime; the serialized backing attempt has completed before the sample.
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

  /// Resolve a user page fault through the production virt director, waiting
  /// through the kernel's pressure thread when backing resolution needs a
  /// frame and none is free (Tarwin sections 13.5 and 14.5). The directed
  /// attempt is complete before the thread sleeps: its transaction has either
  /// published, failed terminally or withdrawn without a publication, and the
  /// memory lock is never held across the wait. `.freed` retries the access
  /// as a fresh directed fault, so backing identity, mapping epoch, consumer
  /// admission and large-page evidence are all re-proven against current
  /// memory state rather than carried across reclamation.
  ///
  /// Reclamation exhaustion and thread interruption resolve to the same
  /// backing-failure exception as the legacy waiting fault entry. Fixed
  /// director-capacity exhaustion remains `.tablesRefused`: it is composition
  /// configuration evidence, not memory pressure, and sleeping cannot create
  /// another transaction slot. An explicit `preferredNode` is the same
  /// first-touch evidence on every retry; without one each retry uses the
  /// machine processor the faulting thread is then executing on, while
  /// backing identity and mapping state are proven again after reclamation.
  @_semantics("tarwin.context.sleepable")
  public func directedPageFaultWaitingForMemory<
    Translations: KernelAddressTranslations, Host: MemoryPressureHost
  >(
    _ fault: PageFault, in map: UInt64, translations: Translations,
    director: borrowing VirtFaultDirector,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>, host: Host,
    fileReadAhead: FileReadAheadContext? = nil, preferredNode: Int? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> PageFaultDisposition where Host.MemoryLock == Lock {
    var waiting = unsafe KernelReclamationWait(pressure: pressure, host: host)  // Invariant: the pressure and host storage is composition-pinned for the kernel lifetime, so the wait machine borrows live state.
    while true {
      let mark = waiting.reclamationMark()
      let result = directedPageFault(
        fault, in: map, translations: translations, director: director,
        fileReadAhead: fileReadAhead, preferredNode: preferredNode,
        firstTouchCPU: host.currentCPU(), invalidateDevice: invalidateDevice)
      _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: pressure is composition-pinned for the kernel lifetime; the directed attempt's transaction is complete before the sample.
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

  /// Service a device PRI/ATS request through the production virt director
  /// with the same reclamation wait a processor fault uses (Tarwin sections
  /// 13.5, 13.12 and 14.5). A wait is entered only for backing-frame
  /// exhaustion, before the joint device publication operation has run; the
  /// same unpublished request is therefore retried after `.freed` with a new
  /// serialized lookup, revocation plan and backing-generation admission.
  /// The device owner publishes nothing while the servicing thread sleeps,
  /// and the memory lock remains free for the pressure thread.
  ///
  /// `publishDevice` must remain the operation for this one unanswered
  /// request across the retries. It is not invoked by attempts that end in
  /// `.waitForMemory`; the first invocation that reaches the publication step
  /// is the request's single completion. Reclamation exhaustion or thread
  /// interruption answers `.exception`, while nil still means the caller is
  /// not a thread that may sleep.
  @_semantics("tarwin.context.sleepable")
  public func directedDeviceFaultWaitingForMemory<
    Translations: KernelAddressTranslations, Host: MemoryPressureHost
  >(
    _ request: DevicePageRequest, translations: Translations,
    director: borrowing VirtFaultDirector,
    publishDevice: @escaping (DirectedDevicePublication, () -> Bool)
      -> DirectedDevicePublicationProof?,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>, host: Host,
    fileReadAhead: FileReadAheadContext? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> ObjectFaultResolution? where Host.MemoryLock == Lock {
    var waiting = unsafe KernelReclamationWait(pressure: pressure, host: host)  // Invariant: the pressure and host storage is composition-pinned for the kernel lifetime, so the wait machine borrows live state.
    while true {
      let mark = waiting.reclamationMark()
      guard let attempt = directedDeviceFault(
        request, translations: translations, director: director,
        publishDevice: publishDevice, fileReadAhead: fileReadAhead,
        invalidateDevice: invalidateDevice)
      else { return nil }
      _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: pressure is composition-pinned for the kernel lifetime; no device publication is outstanding when this sample runs.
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
