// The value a slot operation reports to DeviceKit.md section 20.2 recording.
// Kept apart from the recorder so the non-allocating slot paths can describe
// what they did without the recorder's ring storage.

public enum DeviceRecordingOutcome: UInt8, Equatable, Sendable {
  case completed = 1
  case refused = 2
  case faulted = 3
  case uncertain = 4
}

public enum DeviceRecordingKind: UInt8, Equatable, Sendable {
  case mmio = 1
  case interrupt = 2
  case dma = 3
  case config = 4
}

public enum DeviceRecordingPayload: Equatable, Sendable {
  /// The address is the physical device-register address observed by the
  /// platform trap or hardware trace. Width is bytes and value is zero-extended.
  case mmioRead(address: UInt64, width: UInt8, value: UInt64, outcome: DeviceRecordingOutcome)
  case mmioWrite(address: UInt64, width: UInt8, value: UInt64, outcome: DeviceRecordingOutcome)
  /// Object is the retained Interrupt KOID and key the completion-port key of
  /// the notification. A refused outcome includes a creditless or cancelled vector.
  case interrupt(vector: UInt32, object: UInt64, key: UInt64, outcome: DeviceRecordingOutcome)
  /// Memory is the retained Memory KOID. Offset and length are the exact
  /// pinned span, not a driver-inferred contiguous transfer.
  case dmaMap(
    iova: UInt64, memory: UInt64, offset: UInt64, length: UInt64, access: DmaAccess,
    outcome: DeviceRecordingOutcome)
  case dmaUnmap(iova: UInt64, length: UInt64, outcome: DeviceRecordingOutcome)
  /// Offset is in the function's PCIe configuration space. Width is bytes
  /// and value is zero-extended, matching the kernel-mediated config call.
  case configRead(offset: UInt32, width: UInt8, value: UInt32, outcome: DeviceRecordingOutcome)
  case configWrite(offset: UInt32, width: UInt8, value: UInt32, outcome: DeviceRecordingOutcome)

  public var kind: DeviceRecordingKind {
    switch self {
    case .mmioRead, .mmioWrite: .mmio
    case .interrupt: .interrupt
    case .dmaMap, .dmaUnmap: .dma
    case .configRead, .configWrite: .config
    }
  }

  /// The payload has a shape a recorder could have produced.
  public var wellFormed: Bool {
    func mmio(_ address: UInt64, _ width: UInt8, _ value: UInt64) -> Bool {
      guard width == 1 || width == 2 || width == 4 || width == 8 else { return false }
      let bits = UInt64(width) * 8
      return bits == 64 || value >> bits == 0
    }
    switch self {
    case .mmioRead(let address, let width, let value, _),
      .mmioWrite(let address, let width, let value, _):
      return mmio(address, width, value)
    case .interrupt(_, let object, _, _):
      return object != 0
    case .dmaMap(_, let memory, let offset, let length, _, _):
      guard memory != 0, length != 0 else { return false }
      let (end, overflow) = offset.addingReportingOverflow(length)
      return !overflow && end > offset
    case .dmaUnmap(_, let length, _):
      return length != 0
    case .configRead(let offset, let width, let value, _),
      .configWrite(let offset, let width, let value, _):
      guard width == 1 || width == 2 || width == 4, offset < 4096,
        offset % UInt32(width) == 0
      else { return false }
      let bits = UInt64(width) * 8
      return bits == 32 || UInt64(value) >> bits == 0
    }
  }
}
