import UsbDeviceRing
import TarwinIPC
import UsbHost

// Bulk-Only over the `UsbDevice` ring session: the mass-storage driver in
// its own process, the USB host in its. The SCSI command contract is
// serialized and synchronous from the block worker's side, so the transport
// submits one request, then waits for its completion through the pump the
// caller provides; nothing else the driver does can overtake it. What the
// host enforces (PD-078's time limit, endpoint halts, the session's scope)
// is the same as on the bus; a completion that arrives late for a transfer
// the transport already gave up on is told apart by its tag and ignored.

/// What moves the session's completions while a transfer is on the wire.
/// In a driver process this is the driver runtime: it tells the USB host
/// the session's ring has news and parks the worker on the session's
/// signal. In a test it turns the controller and the ring host.
public protocol UsbRingStoragePump: AnyObject {
  /// The clock the deadline counts, in microseconds.
  var microseconds: UInt64 { get }
  /// Tells the host the ring has news where it must be told, waits for
  /// the session's signal or turns whatever carries completions, and
  /// returns no later than the deadline.
  func awaitSession(deadlineMicroseconds deadline: UInt64)
}

/// Bulk-Only transport over a `UsbDevice` ring session. The transfer
/// region is the bounce memory: command, data and status bytes cross it,
/// and the host's controller never sees a driver-private address. One
/// control lane and one bulk lane suffice because the contract never has
/// two transfers on the wire at once.
public final class UsbRingStoragePipes: USBStoragePipes {
  private var client: UsbDeviceRingClient
  private let region: UsbTransferRegion
  private let pump: any UsbRingStoragePump
  private let timeoutMicroseconds: UInt64
  private var tag: UInt64 = 0

  /// The control lane's offset and size, then the bulk lane's.
  public static let controlOffset: UInt32 = 0
  public static let controlBytes = 1024
  public static let bulkOffset: UInt32 = 4096

  /// `region` is the session's transfer region; everything above
  /// `bulkOffset` is the bulk lane. Larger transfers than it holds are
  /// refused before the wire as out of bounds.
  public init(
    client: consuming UsbDeviceRingClient, region: UsbTransferRegion,
    pump: any UsbRingStoragePump,
    timeoutMicroseconds: UInt64 = UInt64(UsbHostLimits.timeoutMicroseconds)
  ) {
    self.client = client
    self.region = region
    self.pump = pump
    self.timeoutMicroseconds = timeoutMicroseconds
  }

  /// How many bulk bytes the region carries in one transfer.
  public var bulkLaneBytes: Int {
    region.count > Int(Self.bulkOffset) ? region.count - Int(Self.bulkOffset) : 0
  }

  private func sent(_ step: RingStep) throws {
    guard case .transferred = step else { throw StorageError.transport }
  }

  /// Waits for the completion of the operation submitted with `tag`.
  /// Completions of anything else — above all a late answer to a transfer
  /// the transport already gave up on — are dropped.
  private func completion(tag wanted: UInt64) throws -> UsbRingCompletion {
    let start = pump.microseconds
    while true {
      while let completion = client.next().completion {
        if completion.tag == wanted {
          switch completion.status {
          case .completed, .stalled: return completion
          case .deviceRemoved: throw StorageError.detached
          default: throw StorageError.transport
          }
        }
      }
      if pump.microseconds &- start >= timeoutMicroseconds {
        // The deadline passed with no answer: the host is not servicing
        // the session, whatever the bus did.
        throw StorageError.transport
      }
      pump.awaitSession(deadlineMicroseconds: start &+ timeoutMicroseconds)
    }
  }

  private func control(_ setup: UsbSetup, input: Int, output: [UInt8]?) throws -> UsbRingCompletion {
    if let output {
      guard output.count <= Self.controlBytes,
        region.write(offset: Self.controlOffset, output)
      else { throw StorageError.bounds }
    }
    tag &+= 1
    let wanted = tag
    try sent(
      client.control(
        setup, offset: Self.controlOffset, length: UInt16(output?.count ?? input), tag: wanted))
    return try completion(tag: wanted)
  }

  public func getMaxLUN(interface: UInt8) throws -> UInt8? {
    let answer = try control(
      UsbSetup(requestType: 0xa1, request: 0xfe, value: 0, index: UInt16(interface)),
      input: 1, output: nil)
    if answer.status == .stalled { return nil }
    guard answer.transferred == 1,
      let data = region.read(offset: Self.controlOffset, count: 1), data.count == 1
    else { throw StorageError.transport }
    return data[0]
  }

  public func massStorageReset(interface: UInt8) throws {
    let answer = try control(
      UsbSetup(requestType: 0x21, request: 0xff, value: 0, index: UInt16(interface)),
      input: 0, output: [])
    guard answer.status == .completed else { throw StorageError.transport }
  }

  public func bulkIn(_ endpoint: UInt8, count: Int) throws -> (bytes: [UInt8], stalled: Bool) {
    guard count >= 0, count <= bulkLaneBytes else { throw StorageError.bounds }
    tag &+= 1
    let wanted = tag
    try sent(
      client.transfer(
        endpoint: endpoint, offset: Self.bulkOffset, length: UInt32(count), tag: wanted))
    let answer = try completion(tag: wanted)
    guard answer.transferred <= count,
      let data = region.read(offset: Self.bulkOffset, count: Int(answer.transferred))
    else { throw StorageError.transport }
    return (data, answer.status == .stalled)
  }

  public func bulkOut(_ endpoint: UInt8, bytes: [UInt8]) throws -> (sent: Int, stalled: Bool) {
    guard bytes.count <= bulkLaneBytes,
      region.write(offset: Self.bulkOffset, bytes)
    else { throw StorageError.bounds }
    tag &+= 1
    let wanted = tag
    try sent(
      client.transfer(
        endpoint: endpoint, offset: Self.bulkOffset, length: UInt32(bytes.count), tag: wanted))
    let answer = try completion(tag: wanted)
    guard answer.transferred <= bytes.count else { throw StorageError.transport }
    return (Int(answer.transferred), answer.status == .stalled)
  }

  public func clearHalt(_ endpoint: UInt8) throws {
    tag &+= 1
    let wanted = tag
    try sent(client.clearHalt(endpoint: endpoint, tag: wanted))
    _ = try completion(tag: wanted)
  }
}
