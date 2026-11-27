// The native driver-runtime side of `UsbHostEnvironment`: kernel device-object
// calls through LibTessera's gate and NativeDriverKit's exact wire wrappers.
// The xHCI driver itself remains portable; this target is the adapter a native
// USB host driver process instantiates with its slot geometry.

import HIDInput
import HIDSensors
import LibTesseraNative
import LibTesseraTarwin
import NativeDriverKit
import Synchronization
import TarwinABI
import TarwinDeviceKit
import TarwinObject
import UsbHost
import UsbHostDriver

private final class GateBox<G: NativeGate>: @unchecked Sendable {
  var value: G
  init(_ value: G) { self.value = value }
}

private final class SharedGate<G: NativeGate>: @unchecked Sendable {
  private let gate: Mutex<GateBox<G>>
  init(_ gate: G) { self.gate = Mutex(GateBox(gate)) }
  func withLock<R>(_ body: (inout G) throws -> R) rethrows -> R {
    try gate.withLock { box in try body(&box.value) }
  }
}

private func driverError(_ error: NativeDeviceError) -> DriverError {
  if error == .invalidArgument {
    return .invalidRequest("native device call arguments are invalid")
  }
  if error == .malformedReply {
    return .hardware(UInt32(ErrorCode.internal.rawValue), "kernel device answer was malformed")
  }
  return tesseraDriverError(status: error.status, detail: error.detail)
}

private func tesseraDriverError(status: UInt64, detail: UInt64) -> DriverError {
  guard let error = TesseraError(status: status, detail: detail) else {
    return .hardware(UInt32(ErrorCode.internal.rawValue), "kernel call failed without a status")
  }
  switch error.code {
  case .invalidArgument, .outOfRange, .bufferTooSmall:
    return .invalidRequest("native kernel call arguments are invalid")
  case .unsupported:
    return .unsupported("native kernel does not provide the device operation")
  case .outOfMemory, .noSpace, .quotaExceeded, .tooManyHandles:
    return .outOfMemory
  case .deviceLost:
    return .deviceRemoved
  default:
    return .hardware(error.code.rawValue, "native kernel call failed (detail \(error.detail))")
  }
}

private func dmaDriverError(_ error: NativeDmaError) -> DriverError {
  tesseraDriverError(status: error.status, detail: error.detail)
}

@inline(__always)
private func callSucceeded(_ result: CallResult) -> Bool { result.status == 0 }

/// The peer-service half of the USB host runtime. The family/session transport
/// owns these rings and their wakeups; the kernel-resource adapter below does
/// not invent a second service-discovery or capability contract.
public protocol NativeUsbPeers: Sendable {
  func inputStream(device: UsbDeviceInfo, interface: UInt8) throws(DriverError)
    -> InputReportWriter
  func signalInput(slot: UInt8, interface: UInt8)
  func sensorStream(device: UsbDeviceInfo, interface: UInt8) throws(DriverError)
    -> SensorSampleWriter
  func signalSensors(slot: UInt8, interface: UInt8)
  func signalClient(session: UInt16)
}

private struct DmaAllocation {
  let memory: UInt64
  let buffer: UInt64
  let iova: UInt64
  let bytes: UInt64
  let cpuBase: UInt64
}

/// DMA memory of one xHCI slot's IOMMU domain.
///
/// Each allocation is a device-shareable Memory object mapped
/// read/write in the driver and then pinned into the slot's domain as one
/// bidirectional IOVA span. The contiguity the interface promises is in that
/// IOVA space; physical contiguity is not required. xHCI control structures,
/// rings and transfer
/// data are all both read and written by the controller over their lifetime, so a
/// narrower direction would misdescribe the memory. Release closes the DMA
/// buffer before the CPU mapping and Memory object: the kernel's synchronous
/// IOTLB/device-ATC invalidation and unpinning of §19.4 rule 3 therefore finish
/// before the pages can be reused.
private final class NativeUsbDmaMemory<G: NativeGate>: UsbDmaMemory, @unchecked Sendable {
  private struct State {
    var allocations: [UInt64: DmaAllocation] = [:]
    /// First page index of a page inside an allocation, to that allocation's base IOVA.
    var pages: [UInt64: UInt64] = [:]
  }

  private let domain: NativeDmaDomain
  private let gate: SharedGate<G>
  private let pageBytes: UInt64
  private let state = Mutex(State())

  init(domain: NativeDmaDomain, gate: SharedGate<G>, pageBytes: UInt64) {
    self.domain = domain
    self.gate = gate
    self.pageBytes = pageBytes
  }

  deinit {
    let allocations = state.withLock { state -> [DmaAllocation] in
      let values = Array(state.allocations.values)
      state.allocations.removeAll()
      state.pages.removeAll()
      return values
    }
    gate.withLock { gate in
      for allocation in allocations { release(allocation, gate: &gate) }
      _ = NativeHandles.close(domain.handle, gate: &gate)
    }
  }

  private func close(_ handle: UInt64, gate: inout G) {
    guard handle != 0 else { return }
    _ = NativeHandles.close(handle, gate: &gate)
  }

  private func unmap(_ base: UInt64, bytes: UInt64, gate: inout G) {
    guard base != 0, bytes != 0 else { return }
    _ = gate.enter(
      number: TarwinCall.memoryUnmap, registers: CallRegisters(base, bytes))
  }

  private func release(_ allocation: DmaAllocation, gate: inout G) {
    close(allocation.buffer, gate: &gate)
    unmap(allocation.cpuBase, bytes: allocation.bytes, gate: &gate)
    close(allocation.memory, gate: &gate)
  }

  private func roundedBytes(_ bytes: Int) -> UInt64? {
    guard bytes > 0, pageBytes != 0, pageBytes & (pageBytes - 1) == 0 else { return nil }
    let request = UInt64(bytes)
    let mask = pageBytes - 1
    guard request <= UInt64.max - mask else { return nil }
    return (request + mask) & ~mask
  }

  func allocate(bytes: Int) -> Result<UInt64, DriverError> {
    guard let length = roundedBytes(bytes) else {
      return .failure(.invalidRequest("USB DMA allocation size is not representable in whole pages"))
    }
    return state.withLock { state in
      gate.withLock { gate in
        let options = MemoryOptions.deviceShareable
        let made = gate.enter(
          number: TarwinCall.memoryCreate,
          registers: CallRegisters(length, UInt64(options.rawValue)))
        guard callSucceeded(made), made.first != 0 else {
          return .failure(tesseraDriverError(status: made.status, detail: made.detail))
        }
        let memory = made.first
        var base: UInt64 = 0
        var buffer: NativeDmaBuffer?
        var failure: DriverError?

        let protection = Protection.read.union(.write)
        let mapped = gate.enter(
          number: TarwinCall.memoryMap,
          registers: CallRegisters(
            memory, 0, length, UInt64(protection.rawValue), 0, 0))
        if callSucceeded(mapped), mapped.first != 0, UInt(exactly: mapped.first) != nil {
          base = mapped.first
          do throws(NativeDmaError) {
            buffer = try domain.map(
              memory: memory, offset: 0, bytes: length, direction: .bidirectional, gate: &gate)
          } catch {
            failure = dmaDriverError(error)
          }
        } else {
          failure = tesseraDriverError(status: mapped.status, detail: mapped.detail)
        }

        if failure == nil, let buffer {
          var sound = buffer.iova % pageBytes == 0
            && buffer.iova <= UInt64.max - (length - 1)
          if sound {
            var page = buffer.iova / pageBytes
            var checked: UInt64 = 0
            while checked < length {
              if state.pages[page] != nil { sound = false; break }
              page &+= 1
              checked += pageBytes
            }
          }
          if !sound {
            failure = .hardware(
              UInt32(ErrorCode.internal.rawValue), "kernel DMA mapping overlaps or is not page-aligned")
          }
        }
        guard let buffer, failure == nil else {
          if let buffer { close(buffer.handle, gate: &gate) }
          if base != 0 { unmap(base, bytes: length, gate: &gate) }
          close(memory, gate: &gate)
          return .failure(failure ?? .hardware(
            UInt32(ErrorCode.internal.rawValue), "kernel DMA answer was malformed"))
        }
        let allocation = DmaAllocation(
          memory: memory, buffer: buffer.handle, iova: buffer.iova, bytes: length, cpuBase: base)
        state.allocations[buffer.iova] = allocation
        var page = buffer.iova / pageBytes
        var inserted: UInt64 = 0
        while inserted < length {
          state.pages[page] = buffer.iova
          page &+= 1
          inserted += pageBytes
        }
        return .success(buffer.iova)
      }
    }
  }

  func release(_ address: UInt64, bytes: Int) {
    guard let allocation = state.withLock({ state -> DmaAllocation? in
      guard let allocation = state.allocations.removeValue(forKey: address) else { return nil }
      var page = allocation.iova / pageBytes
      var removed: UInt64 = 0
      while removed < allocation.bytes {
        state.pages.removeValue(forKey: page)
        page &+= 1
        removed += pageBytes
      }
      return allocation
    }) else {
      return
    }
    gate.withLock { gate in release(allocation, gate: &gate) }
  }

  /// Look up the allocation containing `address`. The lookup is by the page
  /// the address falls in, so it is constant in the number of live rings and
  /// transfer buffers; release removes exactly the pages it inserted.
  private func lookup(_ state: State, address: UInt64, count: Int)
    -> Result<(DmaAllocation, UInt64), DriverError>
  {
    guard count >= 0 else {
      return .failure(.invalidRequest("USB DMA access length is negative"))
    }
    guard let base = state.pages[address / pageBytes],
      let allocation = state.allocations[base], address >= allocation.iova
    else {
      return .failure(.invalidRequest("USB DMA address is not a live allocation"))
    }
    let offset = address - allocation.iova
    let byteCount = UInt64(count)
    guard offset < allocation.bytes || byteCount == 0 && offset == allocation.bytes,
      byteCount <= allocation.bytes - min(offset, allocation.bytes)
    else {
      return .failure(.invalidRequest("USB DMA access lies outside its allocation"))
    }
    return .success((allocation, offset))
  }

  func read(_ address: UInt64, count: Int) -> Result<[UInt8], DriverError> {
    state.withLock { state in
      switch lookup(state, address: address, count: count) {
      case .failure(let error): return .failure(error)
      case .success((let allocation, let offset)):
        guard allocation.cpuBase <= UInt64.max - offset,
          let base = UInt(exactly: allocation.cpuBase + offset)
        else {
          return .failure(.hardware(
            UInt32(ErrorCode.internal.rawValue), "DMA CPU mapping is not addressable"))
        }
        guard let pointer = UnsafeRawPointer(bitPattern: base) else { return .success([]) }
        return .success(Array(UnsafeRawBufferPointer(start: pointer, count: count)))
      }
    }
  }

  func write(_ address: UInt64, _ bytes: [UInt8]) -> Result<Void, DriverError> {
    state.withLock { state in
      switch lookup(state, address: address, count: bytes.count) {
      case .failure(let error): return .failure(error)
      case .success((let allocation, let offset)):
        guard allocation.cpuBase <= UInt64.max - offset,
          let base = UInt(exactly: allocation.cpuBase + offset),
          let pointer = UnsafeMutableRawPointer(bitPattern: base)
        else {
          return .failure(.hardware(
            UInt32(ErrorCode.internal.rawValue), "DMA CPU mapping is not addressable"))
        }
        bytes.withUnsafeBytes { source in
          if let sourceAddress = source.baseAddress, !bytes.isEmpty {
            pointer.copyMemory(from: sourceAddress, byteCount: bytes.count)
          }
        }
        return .success(())
      }
    }
  }
}

private final class NativeUsbDelay<G: NativeGate>: UsbDelay, @unchecked Sendable {
  private let gate: SharedGate<G>
  init(gate: SharedGate<G>) { self.gate = gate }

  private func monotonic(_ gate: inout G) -> UInt64? {
    let result = gate.enter(
      number: TarwinCall.timeRead,
      registers: CallRegisters(UInt64(Clock.monotonic.rawValue)))
    guard result.status == 0 else { return nil }
    return result.first
  }

  func wait(microseconds: UInt64) {
    gate.withLock { gate in
      guard let start = monotonic(&gate) else { return }
      let nanoseconds = microseconds > UInt64.max / 1000 ? UInt64.max : microseconds * 1000
      let deadline = start > UInt64.max - nanoseconds ? UInt64.max : start + nanoseconds
      while true {
        _ = gate.enter(number: TarwinCall.threadSleep, registers: CallRegisters(deadline))
        guard let now = monotonic(&gate) else { return }
        if now >= deadline { return }
      }
    }
  }
}

private final class NativeUsbInterruptBackend<G: NativeGate>: InterruptSourceBackend,
  @unchecked Sendable
{
  let interrupt: NativeInterrupt
  let gate: SharedGate<G>

  init(interrupt: NativeInterrupt, gate: SharedGate<G>) {
    self.interrupt = interrupt
    self.gate = gate
  }

  func bind(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
    let result = gate.withLock { gate in
      NativeObject.waitAsync(
        interrupt.handle, signals: TarwinSignal.signaled, mode: .level, port: port, key: key,
        gate: &gate)
    }
    guard result.status == 0 else {
      return .failure(tesseraDriverError(status: result.status, detail: result.detail))
    }
    return .success(())
  }

  func complete() -> Result<Void, DriverError> {
    var outcome: Result<Void, DriverError>!
    gate.withLock { gate in
      do throws(NativeDeviceError) {
        try interrupt.complete(gate: &gate)
        outcome = .success(())
      } catch {
        outcome = .failure(driverError(error))
      }
    }
    return outcome
  }

  func setModeration(_ moderation: InterruptModeration) -> Result<Void, DriverError> {
    .failure(.unsupported("wired interrupt moderation is not a kernel device-slot operation"))
  }
}

/// A `UsbHostEnvironment` implemented from a driver process's native kernel
/// gate. `registerBytes` is the exact length of the controller aperture from
/// the DeviceRoot node record the manager used to create the slot (DV-123);
/// the slot wire intentionally carries handles, not a second copy of that
/// geometry. The xHCI node must have exactly one MMIO range. Peer rings and
/// wakeups stay with the family/session transport through `NativeUsbPeers`.
public final class NativeUsbHostEnvironment<G: NativeGate>: UsbHostEnvironment,
  @unchecked Sendable
{
  private let gate: SharedGate<G>
  private let pageBytes: UInt64
  private let registerBytes: UInt64
  private let peers: any NativeUsbPeers

  public init(
    gate: G, pageBytes: UInt64, registerBytes: UInt64, peers: any NativeUsbPeers
  ) {
    self.gate = SharedGate(gate)
    self.pageBytes = pageBytes
    self.registerBytes = registerBytes
    self.peers = peers
  }

  private func nativeSlot(_ handle: DeviceSlotHandle) -> Result<NativeDeviceSlot, DriverError> {
    guard let slot = NativeDeviceSlot(handle: handle.rawValue) else {
      return .failure(.invalidRequest("device slot handle is zero"))
    }
    return .success(slot)
  }

  private func close(_ handles: [UInt64]) {
    guard !handles.isEmpty else { return }
    gate.withLock { gate in
      handles.withUnsafeBufferPointer { _ = NativeHandles.closeMany($0, gate: &gate) }
    }
  }

  public func registers(_ handle: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
    guard pageBytes != 0, pageBytes & (pageBytes - 1) == 0,
      registerBytes != 0, registerBytes % pageBytes == 0
    else {
      return .failure(.invalidRequest("xHCI register mapping is not a nonzero whole number of pages"))
    }
    switch nativeSlot(handle) {
    case .failure(let error): return .failure(error)
    case .success(let slot):
      var outcome: Result<any MmioRegisterBackend, DriverError>!
      gate.withLock { gate in
        do throws(NativeDeviceError) {
          let ranges = try slot.mmioRanges(gate: &gate)
          guard !ranges.isEmpty else { throw NativeDeviceError(status: 10, detail: 0) }
          guard ranges.count == 1 else {
            let handles = ranges.map(\.handle)
            handles.withUnsafeBufferPointer { _ = NativeHandles.closeMany($0, gate: &gate) }
            throw NativeDeviceError.invalidArgument
          }
          let address = try ranges[0].map(
            offset: 0, bytes: registerBytes, cache: .device, gate: &gate)
          guard let base = UInt(exactly: address),
            let backend = VolatileMmioRegisterBackend(baseAddress: base, byteCount: registerBytes)
          else { throw NativeDeviceError.malformedReply }
          outcome = .success(backend)
        } catch {
          outcome = .failure(driverError(error))
        }
      }
      return outcome
    }
  }

  public func memory(_ handle: DeviceSlotHandle) -> Result<any UsbDmaMemory, DriverError> {
    guard pageBytes != 0, pageBytes & (pageBytes - 1) == 0 else {
      return .failure(.invalidRequest("USB DMA allocation size is not a power-of-two page size"))
    }
    switch nativeSlot(handle) {
    case .failure(let error): return .failure(error)
    case .success(let slot):
      var outcome: Result<any UsbDmaMemory, DriverError>!
      gate.withLock { gate in
        do throws(NativeDmaError) {
          let domain = try NativeDmaDomain.acquire(slot: slot.handle, gate: &gate)
          outcome = .success(NativeUsbDmaMemory(domain: domain, gate: self.gate, pageBytes: pageBytes))
        } catch {
          outcome = .failure(dmaDriverError(error))
        }
      }
      return outcome
    }
  }

  public func interrupt(_ handle: DeviceSlotHandle) -> Result<InterruptSource, DriverError> {
    switch nativeSlot(handle) {
    case .failure(let error): return .failure(error)
    case .success(let slot):
      var listed: Result<[NativeInterrupt], DriverError>!
      gate.withLock { gate in
        do throws(NativeDeviceError) {
          listed = .success(try slot.interrupts(gate: &gate))
        } catch {
          listed = .failure(driverError(error))
        }
      }
      switch listed! {
      case .failure(let error): return .failure(error)
      case .success(let interrupts):
        // xHCI uses message-signalled interrupt vectors. Wired interrupts are
        // the pre-MSI inventory form; when none are present the driver asks
        // for one vector instead.
        let interrupt: NativeInterrupt
        if interrupts.isEmpty {
          var allocated: Result<[NativeInterrupt], DriverError>!
          gate.withLock { gate in
            do throws(NativeDeviceError) {
              allocated = .success(try slot.allocateVectors(count: 1, gate: &gate))
            } catch {
              allocated = .failure(driverError(error))
            }
          }
          switch allocated! {
          case .failure(let error): return .failure(error)
          case .success(let vectors):
            guard vectors.count == 1, let first = vectors.first else {
              close(vectors.map { $0.handle })
              return .failure(.hardware(
                UInt32(ErrorCode.internal.rawValue), "kernel returned a malformed interrupt vector inventory"))
            }
            interrupt = first
          }
        } else {
          guard interrupts.count == 1, let first = interrupts.first else {
            close(interrupts.map { $0.handle })
            return .failure(.unsupported("xHCI node does not have exactly one wired interrupt"))
          }
          interrupt = first
        }
        guard let object = InterruptHandle(rawValue: interrupt.handle) else {
          close([interrupt.handle])
          return .failure(.hardware(
            UInt32(ErrorCode.internal.rawValue), "kernel returned a zero interrupt handle"))
        }
        return .success(
          InterruptSource(
            interrupt: object,
            backend: NativeUsbInterruptBackend(interrupt: interrupt, gate: gate)))
      }
    }
  }

  public func delay() -> any UsbDelay { NativeUsbDelay(gate: gate) }

  public func monotonicNanoseconds() -> UInt64 {
    gate.withLock { gate in
      let result = gate.enter(
        number: TarwinCall.timeRead,
        registers: CallRegisters(UInt64(Clock.monotonic.rawValue)))
      return result.status == 0 ? result.first : 0
    }
  }

  public func inputStream(device: UsbDeviceInfo, interface: UInt8) throws(DriverError)
    -> InputReportWriter
  {
    try peers.inputStream(device: device, interface: interface)
  }

  public func signalInput(slot: UInt8, interface: UInt8) {
    peers.signalInput(slot: slot, interface: interface)
  }

  public func sensorStream(device: UsbDeviceInfo, interface: UInt8) throws(DriverError)
    -> SensorSampleWriter
  {
    try peers.sensorStream(device: device, interface: interface)
  }

  public func signalSensors(slot: UInt8, interface: UInt8) {
    peers.signalSensors(slot: slot, interface: interface)
  }

  public func signalClient(session: UInt16) { peers.signalClient(session: session) }
}
