// The native driver-runtime side of `ClockSlot`: kernel device-object calls
// through LibTessera's gate and NativeDriverKit's exact wire wrappers. This
// target is the adapter a native RTC driver process instantiates; the
// portable clock driver itself remains hardware-independent.

import LibTesseraTarwin
import NativeDriverKit
import RealTimeClockDriver
import Synchronization
import TarwinDeviceKit
import TarwinObject

private func driverError(_ error: NativeDeviceError) -> DriverError {
  if error == .invalidArgument {
    return .invalidRequest("native device call arguments are invalid")
  }
  if error == .malformedReply {
    return .hardware(90, "kernel device answer was malformed")
  }
  // Device-call status words are the kernel's private encoding. They are
  // diagnostic evidence, not a second error taxonomy for the portable driver.
  return .hardware(
    UInt32(truncatingIfNeeded: error.status),
    "native device call failed (detail \(error.detail))")
}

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

private final class NativeInterruptBackend<G: NativeGate>: InterruptSourceBackend, @unchecked Sendable {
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
      return .failure(
        .hardware(
          UInt32(truncatingIfNeeded: result.status),
          "interrupt wait binding failed (detail \(result.detail))"))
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

/// A `ClockSlot` implemented from a driver process's native kernel gate.
///
/// MMIO clocks use the slot's single register range, mapped with device
/// attributes at offset zero for `mappingBytes` (the process architecture's
/// page granularity, supplied by the runtime). The x64 CMOS port path and
/// ACPI method firmware path deliberately fail closed here: neither I/O-port
/// grants nor a scalar `firmwareCall` encoding of the Time and Alarm methods
/// is defined by the kernel wire contract.
public final class NativeClockSlot<G: NativeGate>: ClockSlot, @unchecked Sendable {
  private let gate: SharedGate<G>
  private let mappingBytes: UInt64

  public init(gate: G, mappingBytes: UInt64) {
    self.gate = SharedGate(gate)
    self.mappingBytes = mappingBytes
  }

  private func nativeSlot(_ handle: DeviceSlotHandle) -> Result<NativeDeviceSlot, DriverError> {
    guard let slot = NativeDeviceSlot(handle: handle.rawValue) else {
      return .failure(.invalidRequest("device slot handle is zero"))
    }
    return .success(slot)
  }

  private func call<R>(
    _ handle: DeviceSlotHandle,
    _ body: (NativeDeviceSlot, inout G) throws(NativeDeviceError) -> R
  ) -> Result<R, DriverError> {
    let slot: NativeDeviceSlot
    switch nativeSlot(handle) {
    case .failure(let error): return .failure(error)
    case .success(let value): slot = value
    }
    var outcome: Result<R, DriverError>!
    gate.withLock { gate in
      do throws(NativeDeviceError) {
        outcome = .success(try body(slot, &gate))
      } catch {
        outcome = .failure(driverError(error))
      }
    }
    return outcome
  }

  private func close(_ handles: [UInt64]) {
    guard !handles.isEmpty else { return }
    gate.withLock { gate in
      handles.withUnsafeBufferPointer { _ = NativeHandles.closeMany($0, gate: &gate) }
    }
  }

  public func registers(_ handle: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
    guard mappingBytes != 0, mappingBytes & (mappingBytes - 1) == 0 else {
      return .failure(.invalidRequest("RTC MMIO mapping size is not a power-of-two page size"))
    }
    return call(handle) { slot, gate throws(NativeDeviceError) in
      let ranges = try slot.mmioRanges(gate: &gate)
      guard !ranges.isEmpty else { throw NativeDeviceError(status: 10, detail: 0) }
      guard ranges.count == 1 else {
        // A clock node with several register windows is not the hardware
        // contract this driver knows. Do not leak the surplus object names.
        let handles = ranges.map(\.handle)
        handles.withUnsafeBufferPointer { _ = NativeHandles.closeMany($0, gate: &gate) }
        throw NativeDeviceError.invalidArgument
      }
      let address = try ranges[0].map(
        offset: 0, bytes: mappingBytes, cache: .device, gate: &gate)
      guard let base = UInt(exactly: address),
        let backend = VolatileMmioRegisterBackend(baseAddress: base, byteCount: mappingBytes)
      else { throw NativeDeviceError.malformedReply }
      return backend as any MmioRegisterBackend
    }
  }

  public func interrupt(_ handle: DeviceSlotHandle) -> Result<InterruptSource?, DriverError> {
    switch call(handle, { slot, gate throws(NativeDeviceError) in
      try slot.interrupts(gate: &gate)
    }) {
    case .failure(let error): return .failure(error)
    case .success(let interrupts):
      guard !interrupts.isEmpty else { return .success(nil) }
      guard interrupts.count == 1, let first = interrupts.first,
        let object = InterruptHandle(rawValue: first.handle)
      else {
        close(interrupts.map { $0.handle })
        return .failure(.unsupported("clock node does not have exactly one wired interrupt"))
      }
      return .success(
        InterruptSource(
          interrupt: object,
          backend: NativeInterruptBackend(interrupt: first, gate: gate)))
    }
  }

  public func ports(_ handle: DeviceSlotHandle) -> Result<ClockPortBlock, DriverError> {
    .failure(.unsupported("the kernel device slot grants no x64 port block"))
  }

  public func firmware(_ handle: DeviceSlotHandle) -> Result<any ClockFirmware, DriverError> {
    .failure(.unsupported("the scalar firmware-call wire has no clock-method binding"))
  }
}
