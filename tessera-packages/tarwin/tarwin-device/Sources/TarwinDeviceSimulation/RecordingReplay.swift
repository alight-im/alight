import TarwinDevice

// DeviceKit.md section 20.3 recordings replayed with response matching.
// This is the deterministic decision core behind a simulated device: the
// simulator owns device models, memory contents, timing and the driver-facing
// transport. Kernel object identities in a recording are evidence of the
// original execution, not portable match keys for another process or boot.

/// One driver-initiated operation presented to a recording-backed simulated
/// device. Read responses, DMA I/O addresses and interrupt delivery come from
/// the recording; they are never inferred or invented by the replayer.
public enum DeviceRecordingReplayOperation: Equatable, Sendable {
  case mmioRead(address: UInt64, width: UInt8)
  case mmioWrite(address: UInt64, width: UInt8, value: UInt64)
  case configRead(offset: UInt32, width: UInt8)
  case configWrite(offset: UInt32, width: UInt8, value: UInt32)
  /// A DMA creation is matched by the pinned span and direction. Neither the
  /// kernel-selected IOVA nor the original Memory KOID is a portable input:
  /// both belong to the execution that made the recording.
  case dmaMap(offset: UInt64, length: UInt64, access: DmaAccess)
  case dmaUnmap(iova: UInt64, length: UInt64)

  func matches(recorded payload: DeviceRecordingPayload) -> Bool {
    switch (self, payload) {
    case (
      .mmioRead(let address, let width),
      .mmioRead(address: let recordedAddress, width: let recordedWidth, value: _, outcome: _)
    ):
      return address == recordedAddress && width == recordedWidth
    case (
      .mmioWrite(let address, let width, let value),
      .mmioWrite(
        address: let recordedAddress, width: let recordedWidth, value: let recordedValue,
        outcome: _)
    ):
      return address == recordedAddress && width == recordedWidth && value == recordedValue
    case (
      .configRead(let offset, let width),
      .configRead(offset: let recordedOffset, width: let recordedWidth, value: _, outcome: _)
    ):
      return offset == recordedOffset && width == recordedWidth
    case (
      .configWrite(let offset, let width, let value),
      .configWrite(
        offset: let recordedOffset, width: let recordedWidth, value: let recordedValue,
        outcome: _)
    ):
      return offset == recordedOffset && width == recordedWidth && value == recordedValue
    case (
      .dmaMap(let offset, let length, let access),
      .dmaMap(
        iova: _, memory: _, offset: let recordedOffset, length: let recordedLength,
        access: let recordedAccess, outcome: _)
    ):
      return offset == recordedOffset && length == recordedLength && access == recordedAccess
    case (
      .dmaUnmap(let iova, let length),
      .dmaUnmap(iova: let recordedIova, length: let recordedLength, outcome: _)
    ):
      return iova == recordedIova && length == recordedLength
    default:
      return false
    }
  }
}

public enum DeviceRecordingReplayLoadError: Error, Equatable, Sendable {
  case emptyRecording
  case malformedRecordedEvent
  case mixedDevice
  case nonMonotonicTimestamp
  case nonContiguousSequence
}

public enum DeviceRecordingReplayMismatch: Error, Equatable, Sendable {
  /// The driver continued after the final recorded driver operation. A
  /// simulator must surface this as a failed regression rather than invent a
  /// device response.
  case endOfRecording
  /// The next scripted event is device-originated. The simulation must deliver
  /// it before accepting another driver operation; reordering asynchronous
  /// evidence would make the regression test execution rather than the
  /// recording.
  case interruptPending(DeviceRecordingEvent)
  /// An interrupt was requested while the next recording entry was a driver
  /// operation. The operation belongs to the driver under test, so the
  /// simulator cannot consume it as device timing evidence.
  case operationPending(DeviceRecordingEvent)
  /// The operation is not the next recorded operation. The cursor does not
  /// advance, so the exact operation can be diagnosed or retried after the
  /// simulator corrects its ordering.
  case mismatchedOperation(expected: DeviceRecordingEvent)
}

/// Deterministic replay cursor over one contiguous kernel recording. Event
/// consumption is constant work: validation happens once when the recording
/// is loaded, and neither success nor mismatch scans the recording.
///
/// The recording must describe one device epoch. A mixed-device capture can be
/// split by the debugger before simulation; silently interleaving groups would
/// not establish which device produced a response. Overwritten or missing
/// sequence ranges are unusable for response matching because the absent
/// entries may be exactly the operations being matched.
public struct DeviceRecordingReplay: Sendable {
  private let events: [DeviceRecordingEvent]
  private var cursor = 0
  public let group: UInt64
  public let epoch: UInt64

  private init(events: [DeviceRecordingEvent], group: UInt64, epoch: UInt64) {
    self.events = events
    self.group = group
    self.epoch = epoch
  }

  public static func load(
    _ events: [DeviceRecordingEvent]
  ) -> Result<DeviceRecordingReplay, DeviceRecordingReplayLoadError> {
    guard let first = events.first else { return .failure(.emptyRecording) }
    let group = first.group
    let epoch = first.epoch
    var previousSequence = first.sequence
    var previousTimestamp = first.timestamp
    guard first.sequence != 0, first.payload.wellFormed else {
      return .failure(.malformedRecordedEvent)
    }
    guard group != 0, epoch != 0 else { return .failure(.malformedRecordedEvent) }
    for event in events.dropFirst() {
      guard event.payload.wellFormed else { return .failure(.malformedRecordedEvent) }
      guard event.group == group, event.epoch == epoch else { return .failure(.mixedDevice) }
      let (nextSequence, sequenceOverflow) = previousSequence.addingReportingOverflow(1)
      guard event.sequence != 0, !sequenceOverflow, event.sequence == nextSequence else {
        return .failure(.nonContiguousSequence)
      }
      guard event.timestamp >= previousTimestamp else {
        return .failure(.nonMonotonicTimestamp)
      }
      previousSequence = event.sequence
      previousTimestamp = event.timestamp
    }
    return .success(DeviceRecordingReplay(events: events, group: group, epoch: epoch))
  }

  public var eventCount: Int { events.count }
  public var consumedCount: Int { cursor }
  public var remainingCount: Int { events.count - cursor }
  public var finished: Bool { cursor == events.count }

  public var nextEvent: DeviceRecordingEvent? {
    finished ? nil : events[cursor]
  }

  /// Restart the scripted simulation without revalidating the immutable
  /// recording. This is useful for repeated conformance iterations and is
  /// constant work.
  public mutating func reset() {
    cursor = 0
  }

  /// Match and consume the next driver-initiated operation. The returned
  /// event is the authoritative recorded response: read value, kernel-chosen
  /// DMA IOVA, operation outcome, original sequence and timestamp. A mismatch
  /// never advances the cursor.
  public mutating func perform(
    _ operation: DeviceRecordingReplayOperation
  ) -> Result<DeviceRecordingEvent, DeviceRecordingReplayMismatch> {
    guard let event = nextEvent else { return .failure(.endOfRecording) }
    if event.payload.kind == .interrupt { return .failure(.interruptPending(event)) }
    guard operation.matches(recorded: event.payload) else {
      return .failure(.mismatchedOperation(expected: event))
    }
    cursor += 1
    return .success(event)
  }

  /// Deliver the next device-originated interrupt exactly where the recording
  /// places it. The simulator owns mapping the recorded object and key to the
  /// replacement driver instance's objects.
  public mutating func deliverInterrupt()
    -> Result<DeviceRecordingEvent, DeviceRecordingReplayMismatch>
  {
    guard let event = nextEvent else { return .failure(.endOfRecording) }
    guard event.payload.kind == .interrupt else {
      return .failure(.operationPending(event))
    }
    cursor += 1
    return .success(event)
  }
}
