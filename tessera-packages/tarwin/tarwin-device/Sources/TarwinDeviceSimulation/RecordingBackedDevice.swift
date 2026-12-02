// Recording-backed device simulation (DeviceKit.md section 20.3). This
// target joins the kernel recording format in TarwinDevice to the driver
// access interfaces in TarwinDeviceKit. It is hosted simulator machinery,
// not kernel code and not a production device-access path.

import Synchronization
import TarwinDevice
import TarwinDeviceKit

public enum RecordingBackedDeviceLoadError: Error, Equatable, Sendable {
  case invalidRecording(DeviceRecordingReplayLoadError)
}

/// Shared ownership of one replay cursor. Every backend created by one
/// simulation serializes on this cursor, so an interleaved MMIO/configuration
/// recording keeps its exact cross-interface order.
final class SharedRecordingReplay: @unchecked Sendable {
  let cursor: Mutex<DeviceRecordingReplay>

  init(_ replay: DeviceRecordingReplay) {
    cursor = Mutex(replay)
  }
}

func simulatedOutcomeError(_ outcome: DeviceRecordingOutcome) -> DriverError? {
  switch outcome {
  case .completed:
    return nil
  case .refused:
    return .invalidRequest("recorded operation was refused")
  case .faulted, .uncertain:
    return .deviceNotResponding
  }
}

func recordingMismatchError(_ mismatch: DeviceRecordingReplayMismatch) -> DriverError {
  switch mismatch {
  case .endOfRecording:
    return .invalidRequest("driver continued beyond the recording")
  case .interruptPending:
    return .invalidRequest("recorded interrupt is pending")
  case .operationPending:
    return .invalidRequest("recorded driver operation is pending")
  case .mismatchedOperation:
    return .invalidRequest("driver operation does not match the recording")
  }
}

/// One simulation with one immutable recording. Create as many MMIO-range
/// backends as the device has BAR windows; they all consume the same ordered
/// recording. The simulator shell owns memory contents, DMA-buffer objects,
/// interrupt delivery policy and regression reporting.
public final class DeviceRecordingSimulation: Sendable {
  private let shared: SharedRecordingReplay

  private init(replay: DeviceRecordingReplay) {
    shared = SharedRecordingReplay(replay)
  }

  public static func load(
    _ events: [DeviceRecordingEvent]
  ) -> Result<DeviceRecordingSimulation, RecordingBackedDeviceLoadError> {
    switch DeviceRecordingReplay.load(events) {
    case .success(let replay):
      return .success(DeviceRecordingSimulation(replay: replay))
    case .failure(let error):
      return .failure(.invalidRecording(error))
    }
  }

  public var consumedCount: Int {
    shared.cursor.withLock { $0.consumedCount }
  }

  public var remainingCount: Int {
    shared.cursor.withLock { $0.remainingCount }
  }

  public var finished: Bool {
    shared.cursor.withLock { $0.finished }
  }

  /// Reset every backend's shared cursor for another iteration of the same
  /// regression. Validation is not repeated because the recording is immutable.
  public func reset() {
    shared.cursor.withLock { $0.reset() }
  }

  /// Deliver a device-originated interrupt at exactly its recorded position.
  /// The returned recorded object/key are evidence for the simulator shell to
  /// translate into the replacement driver's objects.
  public func deliverInterrupt()
    -> Result<DeviceRecordingEvent, DeviceRecordingReplayMismatch>
  {
    shared.cursor.withLock { $0.deliverInterrupt() }
  }

  /// Make a backend for one MMIO range. `baseAddress` is the physical device
  /// address captured in the recording, not a host pointer; this type never
  /// dereferences it. The range extent is validated before translation so an
  /// overflowing extent cannot alias another range.
  public func mmioBackend(
    baseAddress: UInt64, byteCount: UInt64
  ) -> RecordingReplayMmioBackend? {
    guard byteCount != 0,
      byteCount - 1 <= UInt64.max - baseAddress
    else { return nil }
    return RecordingReplayMmioBackend(
      shared: shared, baseAddress: baseAddress, byteCount: byteCount)
  }

  public func configBackend() -> RecordingReplayConfigBackend {
    RecordingReplayConfigBackend(shared: shared)
  }
}

/// MMIO backend whose every access is answered by exact ordered evidence from
/// a recording. It never synthesizes a device value: reads come from recorded
/// completed evidence, writes must match the recorded value, and a mismatch
/// leaves the shared cursor unmoved.
public struct RecordingReplayMmioBackend: MmioRegisterBackend {
  private let shared: SharedRecordingReplay
  private let baseAddress: UInt64
  public let byteCount: UInt64

  init(shared: SharedRecordingReplay, baseAddress: UInt64, byteCount: UInt64) {
    self.shared = shared
    self.baseAddress = baseAddress
    self.byteCount = byteCount
  }

  private func validatedAddress(
    offset: UInt64, width: MmioAccessWidth
  ) -> Result<UInt64, DriverError> {
    guard offset % width.rawValue == 0 else {
      return .failure(.invalidRequest("unaligned MMIO access"))
    }
    guard offset < byteCount, width.rawValue <= byteCount - offset else {
      return .failure(.invalidRequest("MMIO access is outside its range"))
    }
    return .success(baseAddress + offset)
  }

  public func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    guard ordering != .release else {
      return .failure(.invalidRequest("release is not a read ordering"))
    }
    let address: UInt64
    switch validatedAddress(offset: offset, width: width) {
    case .failure(let error): return .failure(error)
    case .success(let value): address = value
    }
    return shared.cursor.withLock { replay in
      switch replay.perform(.mmioRead(address: address, width: width.rawValueUInt8)) {
      case .failure(let mismatch):
        return .failure(recordingMismatchError(mismatch))
      case .success(let event):
        guard case .mmioRead(_, _, let value, let outcome) = event.payload,
          simulatedOutcomeError(outcome) == nil
        else {
          return .failure(
            simulatedOutcomeError(event.payload.recordingOutcome) ?? .deviceNotResponding)
        }
        return .success(value)
      }
    }
  }

  public func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    guard ordering != .acquire else {
      return .failure(.invalidRequest("acquire is not a write ordering"))
    }
    let address: UInt64
    switch validatedAddress(offset: offset, width: width) {
    case .failure(let error): return .failure(error)
    case .success(let found): address = found
    }
    return shared.cursor.withLock { replay in
      switch replay.perform(.mmioWrite(address: address, width: width.rawValueUInt8, value: value)) {
      case .failure(let mismatch):
        return .failure(recordingMismatchError(mismatch))
      case .success(let event):
        if let error = simulatedOutcomeError(event.payload.recordingOutcome) {
          return .failure(error)
        }
        return .success(())
      }
    }
  }
}

/// PCIe configuration backend consuming the same ordered recording as the
/// MMIO backends. The security-filter behavior of a real slot is outside the
/// simulator backend: the recording already contains exactly what the filtered
/// kernel mediation allowed or refused.
public struct RecordingReplayConfigBackend: ConfigSpaceBackend {
  private let shared: SharedRecordingReplay

  init(shared: SharedRecordingReplay) {
    self.shared = shared
  }

  private func validate(
    _ offset: UInt16, _ width: ConfigSpaceAccessWidth
  ) -> Result<Void, DriverError> {
    guard UInt64(offset) % width.rawValue == 0,
      UInt64(offset) < ConfigSpace.byteCount,
      width.rawValue <= ConfigSpace.byteCount - UInt64(offset)
    else { return .failure(.invalidRequest("unaligned or out-of-range configuration access")) }
    return .success(())
  }

  public func read(
    offset: UInt16, width: ConfigSpaceAccessWidth
  ) -> Result<UInt32, DriverError> {
    if case .failure(let error) = validate(offset, width) { return .failure(error) }
    return shared.cursor.withLock { replay in
      switch replay.perform(.configRead(offset: UInt32(offset), width: width.rawValueUInt8)) {
      case .failure(let mismatch):
        return .failure(recordingMismatchError(mismatch))
      case .success(let event):
        guard case .configRead(_, _, let value, let outcome) = event.payload,
          simulatedOutcomeError(outcome) == nil
        else {
          return .failure(
            simulatedOutcomeError(event.payload.recordingOutcome) ?? .deviceNotResponding)
        }
        return .success(value)
      }
    }
  }

  public func write(
    offset: UInt16, width: ConfigSpaceAccessWidth, value: UInt32
  ) -> Result<Void, DriverError> {
    if case .failure(let error) = validate(offset, width) { return .failure(error) }
    return shared.cursor.withLock { replay in
      switch replay.perform(
        .configWrite(offset: UInt32(offset), width: width.rawValueUInt8, value: value))
      {
      case .failure(let mismatch):
        return .failure(recordingMismatchError(mismatch))
      case .success(let event):
        if let error = simulatedOutcomeError(event.payload.recordingOutcome) {
          return .failure(error)
        }
        return .success(())
      }
    }
  }
}

extension MmioAccessWidth {
  var rawValueUInt8: UInt8 { UInt8(rawValue) }
}

extension ConfigSpaceAccessWidth {
  var rawValueUInt8: UInt8 { UInt8(rawValue) }
}

extension DeviceRecordingPayload {
  var recordingOutcome: DeviceRecordingOutcome {
    switch self {
    case .mmioRead(_, _, _, let outcome), .mmioWrite(_, _, _, let outcome),
      .interrupt(_, _, _, let outcome), .dmaMap(_, _, _, _, _, let outcome),
      .dmaUnmap(_, _, let outcome), .configRead(_, _, _, let outcome),
      .configWrite(_, _, _, let outcome):
      return outcome
    }
  }
}
