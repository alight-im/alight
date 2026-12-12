import TarwinKMetal
import LibTesseraNative
import LibTesseraTarwin

/// The Tarwin fence of an exported KMetal shared event (Tarwin.md sections 22.2 and 22.9), held by the driver whose completion
/// handling signals it.
///
/// The fence's value is one word of memory the driver shares with its
/// device, so the device, the kernel and every CPU read one coherent value;
/// `Fence.signal` writes it before it wakes a waiter.
public struct KMetalTarwinFence<G: NativeGate>: KMetalEventFence {
  public var tessera: LibTessera<G>
  /// The driver's handle, with every right the kernel gave the creator.
  /// It becomes `.invalid` only after the kernel positively answers
  /// ``close()``. Client duplicates remain kernel references of the same
  /// timeline; closing this handle ends only the driver's signaling reference.
  public private(set) var handle: Handle
  /// The value the fence was made with: where its event starts.
  public let initialValue: UInt64

  /// Make the fence of an event for the device behind `slot`. Its value is
  /// the 64-bit word at `offset` of `memory`, which the caller holds
  /// readable and writable; the word holds `initialValue` before the handle
  /// exists.
  public init(
    tessera: LibTessera<G>, slot: Handle, memory: Handle, offset: UInt64,
    initialValue: UInt64 = 0
  ) throws(TesseraError) {
    var tessera = tessera
    handle = try tessera.fenceCreate(
      slot: slot, memory: memory, offset: offset, initial: initialValue)
    self.tessera = tessera
    self.initialValue = initialValue
  }

  public mutating func signal(_ value: UInt64) -> Bool {
    do {
      try tessera.fenceSignal(handle, value: value)
      return true
    } catch {
      return false
    }
  }

  /// A second handle to the same timeline for another holder. Export may
  /// reduce rights and never expands them: the kernel refuses a right the
  /// driver's handle lacks.
  public mutating func export(rights: Rights) throws(TesseraError) -> Handle {
    try tessera.handleDuplicate(handle, rights: rights)
  }

  /// Close the driver-owned handle. The exact kernel object can outlive it
  /// through exported duplicates; what ends here is this driver's ability to
  /// signal or duplicate it again. The handle is invalidated only after the
  /// kernel's positive close, so a failed close remains retryable and a
  /// successful close cannot be consumed twice.
  public mutating func close() throws(TesseraError) {
    try tessera.handleClose(handle)
    handle = .invalid
  }

  /// Wait in the calling thread until the event reaches `value`; the wait
  /// lends this thread's QoS to the device's completion threads.
  public mutating func wait(_ value: UInt64) throws(TesseraError) {
    try tessera.fenceWait(handle, value: value)
  }
}

extension KMetalExportedPresentation where Base: ~Copyable {
  /// A backend whose event is the Tarwin fence `fence`, starting at the
  /// value the fence was made with.
  public init<G: NativeGate>(base: consuming Base, fence: KMetalTarwinFence<G>)
  where Fence == KMetalTarwinFence<G> {
    let value = fence.initialValue
    self.init(base: base, fence: fence, value: value)
  }
}
