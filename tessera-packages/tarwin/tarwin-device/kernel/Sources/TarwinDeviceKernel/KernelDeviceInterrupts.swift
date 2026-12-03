import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinObject
import TarwinSyscall

/// The most handle names one interrupt call writes: the size of the call's
/// scratch on the kernel stack. A device with more wired interrupts, or a
/// driver that wants more vectors, is refused by the query (OutOfMemory);
/// vectors are then allocated over several calls.
public var interruptNamesPerCall: Int { @_semantics("tarwin.context.any") get { 64 } }

extension KernelDeviceContext: InterruptsCallContext {
  /// `DeviceSlot.interrupts` (Tarwin §19.2): install handles to the slot's
  /// wired interrupt objects in the caller's table. As for
  /// `withLockedMmioRanges`, the names are written to the caller's array
  /// after the table and device locks are released, and closed again when
  /// that copy fails for good. Issuing the handles unmasks the interrupts:
  /// an interrupt raises `signaled` on its object, which the driver waits
  /// for or binds to a port with `Object.waitAsync`. One that fires before
  /// the driver has its handle, or whose handles were closed again, stays
  /// masked with its signal raised until a holder completes it.
  // Invariant: `devices` and the process state are the pinned storage the
  // initializers were promised. The scratch bytes are this frame's. The
  // table lock keeps the slot header a name of the table stands for.
  public mutating func withLockedInterrupts(_ query: SlotInterruptsQuery) -> CallResult {
    settle()
    let devices = unsafe self.devices
    guard unsafe devices.pointee.deliversInterrupts else { return failure(10) }
    let machine = calls.machine
    let owner = unsafe calls.process.pointee.koid
    var names = InlineArray<64, UInt64>(repeating: 0)
    var count = 0
    var address: UInt64 = 0
    var slot: UnsafePointer<ObjectHeader>? = nil
    var result = calls.withWriter { table, _ in
      unsafe devices.pointee.withInterrupts { registry, inventory, _ in
        let answer = withUnsafeMutableBytes(of: &names) { raw in
          let words = unsafe raw.assumingMemoryBound(to: UInt64.self)
          return unsafe query.issue(
            owner: owner, table: &table, registry: registry,
            lookup: {
              unsafe slot = $0
              return unsafe inventory($0)
            }, names: words
          ) { to, bytes in
            // The bytes are the scratch itself: they are copied out below.
            address = to
            count = min(bytes.count / 8, interruptNamesPerCall)
            return true
          }
        }
        if answer.status == 0, count != 0, let slot = unsafe slot {
          var hardware = machine.interrupts()
          unsafe devices.pointee.armWired(slot: slot, hardware: &hardware)
        }
        return answer
      }
    }
    if result.status == 0, count != 0 {
      let copied = withUnsafeBytes(of: &names) { bytes in
        unsafe calls.writeBytes(
          to: address, from: UnsafeRawBufferPointer(rebasing: bytes[..<(count * 8)]))
      }
      if !copied {
        result = calls.withWriter { table, lifecycle in
          withUnsafeBytes(of: &names) { bytes in
            unsafe revertInterruptNames(
              UnsafeRawBufferPointer(rebasing: bytes[..<(count * 8)]), in: &table
            ) { unsafe lifecycle.retire($0) }
          }
        }
      }
    }
    settle()
    return result
  }

  /// `DeviceSlot.allocateVectors` (Tarwin §19.2): allocate MSI or MSI-X
  /// vectors for the leased device, routed and interrupt-remapped by the
  /// machine, and install handles to their objects. Either the driver
  /// receives every handle and the vectors are unmasked, or the vectors
  /// are given back and nothing was published.
  // Invariant: As for `withLockedInterrupts`. The address of the first
  // vector object kept across the user copy is only located in the space's
  // storage afterwards, and matched there against the object's koid.
  public mutating func withLockedVectorAllocation(_ query: SlotAllocateVectorsQuery)
    -> CallResult
  {
    settle()
    let devices = unsafe self.devices
    guard unsafe devices.pointee.deliversInterrupts else { return failure(10) }
    let machine = calls.machine
    let owner = unsafe calls.process.pointee.koid
    let job = unsafe calls.process.pointee.job
    var names = InlineArray<64, UInt64>(repeating: 0)
    var count = 0
    var address: UInt64 = 0
    var slot: UnsafePointer<ObjectHeader>? = nil
    var first: UnsafePointer<ObjectHeader>? = nil
    var koid: UInt64 = 0
    var allocated = 0
    var result = calls.withWriter { table, _ in
      unsafe devices.pointee.withInterrupts { registry, _, binding in
        var hardware = machine.interrupts()
        return withUnsafeMutablePointer(to: &hardware) { hardware in
          withUnsafeMutableBytes(of: &names) { raw in
          let words = unsafe raw.assumingMemoryBound(to: UInt64.self)
          return
            unsafe query.issue(
              owner: owner, table: &table, registry: registry,
              lookup: {
                unsafe slot = $0
                return unsafe binding($0)
              },
              allocate: { _, _, wanted in
                guard let slot = unsafe slot,
                  let made = unsafe devices.pointee.allocateVectors(
                    slot: slot, count: Int(wanted), job: job, hardware: &hardware.pointee)
                else { return nil }
                unsafe first = made.object(at: 0)
                unsafe koid = made.object(at: 0).pointee.koid
                allocated = made.count
                return made
              },
              releaseAllocation: { given in
                unsafe devices.pointee.releaseVectors(
                  first: given.object(at: 0), koid: given.object(at: 0).pointee.koid,
                  count: given.count, hardware: &hardware.pointee)
                unsafe first = nil
                allocated = 0
              }, names: words
            ) { to, bytes in
              address = to
              count = min(bytes.count / 8, interruptNamesPerCall)
              return true
            }
          }
        }
      }
    }
    if result.status == 0, let first = unsafe first {
      let copied = withUnsafeBytes(of: &names) { bytes in
        unsafe calls.writeBytes(
          to: address, from: UnsafeRawBufferPointer(rebasing: bytes[..<(count * 8)]))
      }
      if copied {
        unsafe devices.pointee.withInterrupts { _, _, _ in
          var hardware = machine.interrupts()
          unsafe devices.pointee.arm(
            first: first, koid: koid, count: allocated, hardware: &hardware)
        }
      } else {
        result = calls.withWriter { table, lifecycle in
          let answer = withUnsafeBytes(of: &names) { bytes in
            unsafe revertInterruptNames(
              UnsafeRawBufferPointer(rebasing: bytes[..<(count * 8)]), in: &table
            ) { unsafe lifecycle.retire($0) }
          }
          unsafe devices.pointee.withInterrupts { _, _, _ in
            var hardware = machine.interrupts()
            unsafe devices.pointee.releaseVectors(
              first: first, koid: koid, count: allocated, hardware: &hardware)
          }
          return answer
        }
      }
    }
    settle()
    return result
  }
}

extension KernelDeviceContext: InterruptCallContext {
  /// `Interrupt.complete` (Tarwin §18.2 rule 1): the driver has handled
  /// the device, so the delivery is cleared and the source unmasked.
  // Invariant: `devices` is the pinned storage the initializer was
  // promised; the provider holds a reference to the header.
  public mutating func withLockedLine(
    _ object: UnsafePointer<ObjectHeader>, rearm: borrowing InterruptRearm
  ) -> UInt32 {
    var hardware = calls.machine.interrupts()
    return unsafe devices.pointee.complete(object, rearm: rearm, hardware: &hardware)
  }
}
