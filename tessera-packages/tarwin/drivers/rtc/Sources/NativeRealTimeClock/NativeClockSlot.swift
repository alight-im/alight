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

private func packTimeAlarmBuffer(_ bytes: [UInt8]) -> [UInt64] {
  var words = [UInt64](repeating: 0, count: 2)
  for (index, byte) in bytes.prefix(16).enumerated() {
    words[index / 8] |= UInt64(byte) << UInt64((index % 8) * 8)
  }
  return words
}

private func unpackTimeAlarmBuffer(_ words: [UInt64]) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 16)
  for index in bytes.indices {
    bytes[index] = UInt8(truncatingIfNeeded: words[index / 8] >> UInt64((index % 8) * 8))
  }
  return bytes
}

/// The ACPI Time and Alarm device's scalar firmware-service contract
/// (decision PD-132). Every service is one control method; its arguments
/// and answers travel as words because `DeviceSlot.firmwareCall` carries no
/// memory references. `_GRT` and `_SRT`'s fixed sixteen-byte time buffer is
/// packed little-endian into two words.
private enum NativeTimeAlarmService: UInt32 {
  case capabilities = 0  // _GCP: no input, one integer output
  case readTime = 1  // _GRT: no input, two packed-buffer words out
  case setTime = 2  // _SRT: two packed-buffer words in, one integer output
  case wakeStatus = 3  // _GWS: timer in, one integer output
  case clearWakeStatus = 4  // _CWS: timer in, one integer output
  case setTimerPolicy = 5  // _STP: timer and policy in, one integer output
  case setTimerValue = 6  // _STV: timer and seconds in, one integer output

  var inputs: Int {
    switch self {
    case .capabilities, .readTime: return 0
    case .setTime, .setTimerPolicy, .setTimerValue: return 2
    case .wakeStatus, .clearWakeStatus: return 1
    }
  }

  var outputs: Int {
    switch self {
    case .readTime: return 2
    default: return 1
    }
  }
}

/// The control methods of an ACPI Time and Alarm device reached through its
/// slot's mediated firmware services. The adapter validates the method and
/// marshals only the fixed scalar contract above; whether a method exists
/// and what firmware does with it remain the kernel's and firmware's answers.
public struct NativeClockFirmware<G: NativeGate>: ClockFirmware, @unchecked Sendable {
  private let slot: NativeDeviceSlot
  private let gate: SharedGate<G>

  fileprivate init(slot: NativeDeviceSlot, gate: SharedGate<G>) {
    self.slot = slot
    self.gate = gate
  }

  private func words(
    _ service: NativeTimeAlarmService, inputs: [UInt64]
  ) -> Result<[UInt64], DriverError> {
    guard inputs.count == service.inputs else {
      return .failure(.invalidRequest("firmware method arguments do not have its shape"))
    }
    var outcome: Result<[UInt64], DriverError>!
    gate.withLock { gate in
      do throws(NativeDeviceError) {
        outcome = .success(
          try slot.firmwareCall(
            service: service.rawValue, inputs: inputs, outputCount: service.outputs, gate: &gate))
      } catch {
        outcome = .failure(driverError(error))
      }
    }
    return outcome
  }

  private func integer(
    _ service: NativeTimeAlarmService, inputs: [UInt64]
  ) -> Result<ClockFirmwareValue?, DriverError> {
    switch words(service, inputs: inputs) {
    case .failure(let error): return .failure(error)
    case .success(let output):
      guard output.count == 1 else { return .failure(.hardware(90, "firmware answer was malformed")) }
      return .success(.integer(output[0]))
    }
  }

  public func evaluate(
    _ method: String, _ arguments: [ClockFirmwareValue]
  ) -> Result<ClockFirmwareValue?, DriverError> {
    func integers(_ count: Int) -> [UInt64]? {
      guard arguments.count == count else { return nil }
      var words: [UInt64] = []
      for argument in arguments {
        guard case .integer(let word) = argument else { return nil }
        words.append(word)
      }
      return words
    }
    switch method {
    case "_GCP":
      guard let input = integers(0) else {
        return .failure(.invalidRequest("_GCP takes no arguments"))
      }
      return integer(.capabilities, inputs: input)
    case "_GRT":
      guard let input = integers(0) else {
        return .failure(.invalidRequest("_GRT takes no arguments"))
      }
      switch words(.readTime, inputs: input) {
      case .failure(let error): return .failure(error)
      case .success(let output):
        guard output.count == 2 else {
          return .failure(.hardware(90, "firmware answer was malformed"))
        }
        return .success(.buffer(unpackTimeAlarmBuffer(output)))
      }
    case "_SRT":
      guard arguments.count == 1, case .buffer(let bytes) = arguments[0], bytes.count == 16 else {
        return .failure(.invalidRequest("_SRT takes one sixteen-byte time buffer"))
      }
      return integer(.setTime, inputs: packTimeAlarmBuffer(bytes))
    case "_GWS":
      guard let input = integers(1) else {
        return .failure(.invalidRequest("_GWS takes one timer number"))
      }
      return integer(.wakeStatus, inputs: input)
    case "_CWS":
      guard let input = integers(1) else {
        return .failure(.invalidRequest("_CWS takes one timer number"))
      }
      return integer(.clearWakeStatus, inputs: input)
    case "_STP":
      guard let input = integers(2) else {
        return .failure(.invalidRequest("_STP takes a timer number and a policy"))
      }
      return integer(.setTimerPolicy, inputs: input)
    case "_STV":
      guard let input = integers(2) else {
        return .failure(.invalidRequest("_STV takes a timer number and a seconds value"))
      }
      return integer(.setTimerValue, inputs: input)
    default:
      return .failure(.unsupported("time and alarm firmware has no method \(method)"))
    }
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
/// page granularity, supplied by the runtime). ACPI Time and Alarm clocks use
/// the slot's mediated scalar firmware services (decision PD-132). The x64
/// CMOS port path deliberately fails closed here: the kernel wire contract
/// grants no I/O-port block.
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
    switch nativeSlot(handle) {
    case .failure(let error): return .failure(error)
    case .success(let slot): return .success(NativeClockFirmware(slot: slot, gate: gate))
    }
  }
}
