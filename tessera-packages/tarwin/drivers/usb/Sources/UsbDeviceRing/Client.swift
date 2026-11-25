import Synchronization
import TarwinIPC
import UsbHost

/// The class driver's side of the ring: writes requests, reads completions.
/// Transfer data and packet tables are the caller's to place in the
/// transfer region before a request and to read after its completion.
public struct UsbDeviceRingClient: ~Copyable {
  private var requests: RingEndpoint
  private var completions: RingEndpoint

  public init?(ring: UnsafeBufferPointer<Atomic<UInt32>>) {
    guard let requests = RingEndpoint(fresh: ring, completion: false, producer: true),
      let completions = RingEndpoint(fresh: ring, completion: true, producer: false)
    else { return nil }
    self.requests = requests
    self.completions = completions
  }

  private mutating func send(
    _ operation: UsbRingOperation, endpoint: UInt8, tag: UInt64, offset: UInt32 = 0,
    length: UInt32 = 0, setup: (UInt32, UInt32) = (0, 0), count: UInt32 = 0, table: UInt32 = 0
  ) -> RingStep {
    var record = RingRecord()
    record.words[0] = UInt32(operation.rawValue) | UInt32(endpoint) << 8
    record.words[1] = UInt32(truncatingIfNeeded: tag)
    record.words[2] = UInt32(truncatingIfNeeded: tag >> 32)
    record.words[3] = offset
    record.words[4] = length
    record.words[5] = setup.0
    record.words[6] = setup.1
    record.words[7] = count
    record.words[8] = table
    return requests.push(record)
  }

  /// A control transfer; `length` bytes at `offset` are sent, or filled
  /// when the request's direction is device-to-host.
  public mutating func control(_ setup: UsbSetup, offset: UInt32 = 0, length: UInt16 = 0, tag: UInt64)
    -> RingStep
  {
    send(
      .control, endpoint: 0, tag: tag, offset: offset, length: UInt32(length),
      setup: (
        UInt32(setup.requestType) | UInt32(setup.request) << 8 | UInt32(setup.value) << 16,
        UInt32(setup.index) | UInt32(length) << 16
      ))
  }

  /// A bulk or interrupt transfer; the endpoint address gives the direction.
  /// `stream` names the bulk stream on an endpoint switched to streams.
  public mutating func transfer(
    endpoint: UInt8, offset: UInt32, length: UInt32, stream: UInt16 = 0, tag: UInt64
  ) -> RingStep {
    send(
      .transfer, endpoint: endpoint, tag: tag, offset: offset, length: length,
      count: UInt32(stream))
  }

  /// Switches a bulk endpoint to streams; the completion's byte count is
  /// how many it has.
  public mutating func enableStreams(endpoint: UInt8, count: UInt16, tag: UInt64) -> RingStep {
    send(.enableStreams, endpoint: endpoint, tag: tag, count: UInt32(count))
  }
  public mutating func disableStreams(endpoint: UInt8, tag: UInt64) -> RingStep {
    send(.disableStreams, endpoint: endpoint, tag: tag)
  }

  /// An isochronous transfer of `packets` packets whose lengths are the
  /// words at `table`; `length` is their sum.
  public mutating func isochronous(
    endpoint: UInt8, offset: UInt32, length: UInt32, packets: UInt32, table: UInt32, tag: UInt64
  ) -> RingStep {
    send(
      .isochronous, endpoint: endpoint, tag: tag, offset: offset, length: length, count: packets,
      table: table)
  }

  public mutating func cancel(endpoint: UInt8, tag: UInt64) -> RingStep {
    send(.cancel, endpoint: endpoint, tag: tag)
  }
  public mutating func clearHalt(endpoint: UInt8, tag: UInt64) -> RingStep {
    send(.clearHalt, endpoint: endpoint, tag: tag)
  }
  public mutating func setInterface(_ interface: UInt8, alternate: UInt8, tag: UInt64) -> RingStep {
    send(.setInterface, endpoint: interface, tag: tag, count: UInt32(alternate))
  }

  /// Suspends the device; `remoteWakeup` asks that it be armed to wake itself.
  public mutating func suspend(remoteWakeup: Bool, tag: UInt64) -> RingStep {
    send(.suspend, endpoint: 0, tag: tag, count: remoteWakeup ? 1 : 0)
  }
  public mutating func resume(tag: UInt64) -> RingStep {
    send(.resume, endpoint: 0, tag: tag)
  }
  /// Resets the device's port. Once this completes the device is leaving
  /// the bus: the session ends, and what answers after the reset is a new
  /// device.
  public mutating func reset(tag: UInt64) -> RingStep {
    send(.reset, endpoint: 0, tag: tag)
  }

  /// The next completion. With none, `step` is the ring's reason: `.wait`
  /// when the host has published nothing more.
  public mutating func next() -> (completion: UsbRingCompletion?, step: RingStep) {
    var record = RingRecord()
    let step = completions.pop(into: &record)
    guard case .transferred = step else { return (nil, step) }
    // The host is trusted by its clients, but a record is still decoded
    // rather than assumed.
    guard let completion = UsbRingCompletion(record) else { return (nil, .invalidPeer) }
    return (completion, step)
  }
}
