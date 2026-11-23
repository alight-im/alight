// One SCMI channel from this system (the agent) to the platform, over the
// shared-memory transport: the agent writes a command into an area both
// sides see, hands the area to the platform by clearing its "free" flag,
// rings a doorbell (a mailbox, or a call into firmware), and the platform
// hands the area back with its answer in it. One command is in flight at a
// time, and every wait is bounded.

import TarwinDeviceKit

/// What tells the platform there is a command in the area: a mailbox's
/// doorbell register, or a call into firmware (which may only return once
/// the command is done).
public protocol SCMIDoorbell: Sendable {
  func ring() -> Result<Void, DriverError>
}

/// What the channel needs of the driver's process besides the area.
public protocol SCMIWaiter: Sendable {
  /// Waits for one delivery of the channel's completion interrupt, at most
  /// `microseconds`. True when it was delivered: the kernel has masked it
  /// until `interruptHandled`.
  func awaitInterrupt(microseconds: UInt32) -> Bool
  /// The channel has been looked at since the last delivery.
  func interruptHandled()
  func pause(microseconds: UInt32)
  /// Monotonic time.
  func nanoseconds() -> UInt64
}

public struct SCMIChannelConfiguration: Equatable, Sendable {
  /// Whether the platform's completion interrupt is bound. Without one the
  /// channel polls the area.
  public var interruptDriven: Bool
  /// The longest the platform is given to answer one command.
  public var responseMicroseconds: UInt32
  /// How many times a command the platform is too busy for is sent again.
  public var busyRetries: Int

  public init(
    interruptDriven: Bool, responseMicroseconds: UInt32 = 100_000, busyRetries: Int = 3
  ) {
    self.interruptDriven = interruptDriven
    self.responseMicroseconds = responseMicroseconds
    self.busyRetries = busyRetries
  }
}

public struct SCMICounters: Equatable, Sendable {
  public var commands: UInt64 = 0
  /// Commands the platform answered with an error.
  public var refusals: UInt64 = 0
  public var busyRetries: UInt64 = 0
  public var timeouts: UInt64 = 0
  /// Answers that were not an answer to the command: a bad length, another
  /// command's header, the area's error flag.
  public var malformedAnswers: UInt64 = 0
}

/// The platform's status of a command.
enum SCMIStatus {
  static let success: Int32 = 0
  static let notSupported: Int32 = -1
  static let invalidParameters: Int32 = -2
  static let denied: Int32 = -3
  static let notFound: Int32 = -4
  static let outOfRange: Int32 = -5
  static let busy: Int32 = -6

  static func error(_ status: Int32, _ what: String) -> DriverError {
    switch status {
    case notSupported: return .unsupported("the platform does not support " + what)
    case invalidParameters, outOfRange:
      return .invalidRequest("the platform refuses the parameters of " + what)
    case denied: return .invalidRequest("the platform keeps " + what + " from this system")
    case notFound: return .invalidRequest("the platform has nothing for " + what)
    default: return .hardware(UInt32(bitPattern: status), "the platform failed " + what)
    }
  }
}

struct SCMIChannel: Sendable {
  /// The area (the specification's shared memory transport).
  enum Area {
    static let status: UInt64 = 0x04
    static let flags: UInt64 = 0x10
    static let length: UInt64 = 0x14
    static let header: UInt64 = 0x18
    static let payload: UInt64 = 0x1c
    static let free: UInt32 = 1 << 0
    static let error: UInt32 = 1 << 1
    static let interruptOnCompletion: UInt32 = 1 << 0
  }

  private let memory: any MmioRegisterBackend
  private let doorbell: any SCMIDoorbell
  private let waiter: any SCMIWaiter
  let configuration: SCMIChannelConfiguration
  /// The most 32-bit values a command or an answer can carry after its
  /// header.
  let capacity: Int
  private var token: UInt32 = 0
  private(set) var counters = SCMICounters()

  init(
    memory: any MmioRegisterBackend, doorbell: any SCMIDoorbell, waiter: any SCMIWaiter,
    configuration: SCMIChannelConfiguration
  ) throws(DriverError) {
    // Room for a header, a status and the sixteen characters of a name is
    // the least any protocol here needs.
    guard memory.byteCount >= Area.payload + 4 * 6, memory.byteCount <= 1 << 20 else {
      throw .invalidRequest("the shared memory area is not one a channel can use")
    }
    self.memory = memory
    self.doorbell = doorbell
    self.waiter = waiter
    self.configuration = configuration
    capacity = Int((memory.byteCount - Area.payload) / 4)
  }

  private func load(_ offset: UInt64) throws(DriverError) -> UInt32 {
    UInt32(
      truncatingIfNeeded: try memory.load(offset: offset, width: .u32, ordering: .ordered).get())
  }
  private func store(_ offset: UInt64, _ value: UInt32) throws(DriverError) {
    try memory.store(offset: offset, width: .u32, value: UInt64(value), ordering: .ordered).get()
  }

  /// Waits until the platform has given the area back. False when it has
  /// not within the time it is given to answer.
  private func awaitFree(interrupt: Bool) throws(DriverError) -> Bool {
    let deadline = waiter.nanoseconds() &+ UInt64(configuration.responseMicroseconds) * 1000
    var poll: UInt32 = 10
    while true {
      if try load(Area.status) & Area.free != 0 { return true }
      let now = waiter.nanoseconds()
      guard now < deadline else { return false }
      let remaining = UInt32(clamping: (deadline - now + 999) / 1000)
      if interrupt {
        if waiter.awaitInterrupt(microseconds: remaining) { waiter.interruptHandled() }
      } else {
        waiter.pause(microseconds: min(poll, remaining))
        poll = min(poll * 2, 500)
      }
    }
  }

  /// Sends one command and returns the platform's status and what follows
  /// it.
  private mutating func exchange(
    header: UInt32, _ parameters: [UInt32]
  ) throws(DriverError) -> (status: Int32, values: [UInt32]) {
    // The platform may still hold the area for a command it was too slow
    // with: what it writes then would land on this one.
    guard try awaitFree(interrupt: false) else {
      counters.timeouts += 1
      throw .deviceNotResponding
    }
    try store(
      Area.flags, configuration.interruptDriven ? Area.interruptOnCompletion : 0)
    try store(Area.length, UInt32(4 + 4 * parameters.count))
    try store(Area.header, header)
    for (index, value) in parameters.enumerated() {
      try store(Area.payload + UInt64(4 * index), value)
    }
    try store(Area.status, 0)
    try doorbell.ring().get()
    guard try awaitFree(interrupt: configuration.interruptDriven) else {
      counters.timeouts += 1
      throw .deviceNotResponding
    }
    guard try load(Area.status) & Area.error == 0 else {
      counters.malformedAnswers += 1
      throw .hardware(0, "the platform could not read the command")
    }
    let length = Int(try load(Area.length))
    // A header and a status at least, in whole values, inside the area.
    guard length >= 8, length % 4 == 0, length / 4 - 1 <= capacity else {
      counters.malformedAnswers += 1
      throw .hardware(
        UInt32(truncatingIfNeeded: length), "the platform's answer has no valid length")
    }
    guard try load(Area.header) == header else {
      counters.malformedAnswers += 1
      throw .hardware(0, "the platform answered another command")
    }
    let status = Int32(bitPattern: try load(Area.payload))
    var values: [UInt32] = []
    values.reserveCapacity(length / 4 - 2)
    for index in 1..<(length / 4 - 1) {
      values.append(try load(Area.payload + UInt64(4 * index)))
    }
    return (status, values)
  }

  /// Runs one command of `protocolID`. Returns what follows the status in
  /// the answer, which holds at least `atLeast` values; `what` names the
  /// command in errors.
  mutating func call(
    _ protocolID: UInt8, _ message: UInt8, _ parameters: [UInt32] = [], atLeast: Int = 0,
    _ what: String
  ) throws(DriverError) -> [UInt32] {
    guard parameters.count <= capacity else {
      throw .invalidRequest("the command does not fit the channel")
    }
    var attempt = 0
    while true {
      token = (token + 1) & 0x3ff
      let header = UInt32(message) | UInt32(protocolID) << 10 | token << 18
      counters.commands += 1
      let (status, values) = try exchange(header: header, parameters)
      if status == SCMIStatus.busy, attempt < configuration.busyRetries {
        attempt += 1
        counters.busyRetries += 1
        waiter.pause(microseconds: 100 << UInt32(min(attempt, 6)))
        continue
      }
      guard status == SCMIStatus.success else {
        counters.refusals += 1
        throw SCMIStatus.error(status, what)
      }
      guard values.count >= atLeast else {
        counters.malformedAnswers += 1
        throw .hardware(UInt32(values.count), "the platform's answer to " + what + " is short")
      }
      return values
    }
  }
}

/// The characters of a name in an answer: bytes in the values' memory
/// order, up to the first zero.
func scmiName(_ values: ArraySlice<UInt32>) -> String {
  var bytes: [UInt8] = []
  outer: for value in values {
    for shift in stride(from: UInt32(0), to: 32, by: 8) {
      let byte = UInt8(truncatingIfNeeded: value >> shift)
      if byte == 0 { break outer }
      bytes.append(byte)
    }
  }
  return String(decoding: bytes, as: UTF8.self)
}
