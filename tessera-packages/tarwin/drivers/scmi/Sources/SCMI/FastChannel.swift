// SCMI fastchannels (Arm DEN 0056): small shared-memory operational
// interfaces described by the platform one domain and message at a time.
// A fastchannel carries exactly the operation's values, without a message
// header or completion status; a set is published by the ordered memory
// writes and, when the description carries a doorbell, the exact masked
// doorbell write. A missing or unusable fastchannel is never a protocol
// failure: the operation keeps its ordinary command form.

import TarwinDeviceKit

/// Maps one piece of platform-described shared memory into the driver
/// process. The environment remains the trust boundary for which physical
/// addresses may be mapped; the platform's fastchannel description is only
/// evidence of where its own operational memory is.
struct SCMIFastChannelMemoryMapping: Sendable {
  let map: @Sendable (UInt64, UInt64) -> Result<(any MmioRegisterBackend)?, DriverError>
}

/// The doorbell half of one fastchannel. Width and masks are the exact
/// attributes of the platform's description: the preserved bits are read
/// only when the preserve mask is nonzero, and the write is one access of
/// the described width.
struct SCMIFastChannelDoorbell: Sendable {
  let memory: any MmioRegisterBackend
  let width: MmioAccessWidth
  let setMask: UInt64
  let preserveMask: UInt64

  func ring() throws(DriverError) {
    var value = setMask
    if preserveMask != 0 {
      let current = try memory.load(offset: 0, width: width, ordering: .ordered).get()
      value |= current & preserveMask
    }
    try memory.store(offset: 0, width: width, value: value, ordering: .ordered).get()
  }
}

/// One mapped fastchannel memory area. The payload offset and width are
/// fixed by the message whose channel this is; malformed or short mappings
/// are rejected when the channel is described.
struct SCMIFastChannel: Sendable {
  let memory: any MmioRegisterBackend
  let doorbell: SCMIFastChannelDoorbell?
  /// The platform's rate-limit evidence in microseconds. It is discovery
  /// evidence for a caller that schedules around the channel; the family
  /// operations themselves do not invent throttling.
  let rateLimitMicroseconds: UInt32

  func loadWord(_ offset: UInt64) throws(DriverError) -> UInt32 {
    UInt32(truncatingIfNeeded: try memory.load(offset: offset, width: .u32, ordering: .ordered).get())
  }

  func storeWord(_ offset: UInt64, _ value: UInt32) throws(DriverError) {
    try memory.store(offset: offset, width: .u32, value: UInt64(value), ordering: .ordered).get()
  }

  func loadByte(_ offset: UInt64) throws(DriverError) -> UInt8 {
    UInt8(truncatingIfNeeded: try memory.load(offset: offset, width: .u8, ordering: .ordered).get())
  }

  func storeByte(_ offset: UInt64, _ value: UInt8) throws(DriverError) {
    try memory.store(offset: offset, width: .u8, value: UInt64(value), ordering: .ordered).get()
  }

  func ringDoorbell() throws(DriverError) {
    try doorbell?.ring()
  }
}

/// The performance operational fastchannels of one domain. Each is
/// independently optional because message attributes are per-message
/// evidence even when the domain advertises fastchannels generally.
struct SCMIPerformanceFastChannels: Sendable {
  var levelGet: SCMIFastChannel?
  var levelSet: SCMIFastChannel?
  var limitsGet: SCMIFastChannel?
  var limitsSet: SCMIFastChannel?
  var sustainedLevelReduce: SCMIFastChannel?
}

/// One lazily discovered QoS fastchannel. Unlike the level and limits
/// operations, the channel is unique not only by domain and message but by
/// the exact capability descriptor whose value its memory carries.
struct SCMIPerformanceQoSFastChannelKey: Hashable, Sendable {
  var domain: Int
  var descriptor: UInt32
  var message: UInt8
}

/// The powercap operational fastchannels of one domain and concurrent
/// power-limit selector. Version 2 uses the averaging-interval channels as
/// its one PAI; version 3 separates MAI, per-CPL CAI and the measurement
/// power channel exactly as the wire does.
struct SCMIPowercapFastChannels: Sendable {
  var capGet: SCMIFastChannel?
  var capSet: SCMIFastChannel?
  var measurementAveragingIntervalGet: SCMIFastChannel?
  var measurementAveragingIntervalSet: SCMIFastChannel?
  var cappingAveragingIntervalGet: SCMIFastChannel?
  var cappingAveragingIntervalSet: SCMIFastChannel?
  var measurementsGet: SCMIFastChannel?
}

extension SCMIPlatform {
  /// The width encoding of a fastchannel doorbell description: bits 2...1
  /// are the power-of-two byte width exponent.
  static func fastChannelDoorbellWidth(_ attributes: UInt32) throws(DriverError)
    -> MmioAccessWidth
  {
    switch (attributes >> 1) & 3 {
    case 0: return .u8
    case 1: return .u16
    case 2: return .u32
    default: return .u64
    }
  }

  /// Describes and maps one fastchannel. Nil means the operation remains
  /// command-based: the message has no fastchannel evidence, the platform
  /// refuses the optional description, or this composition cannot map the
  /// described memory. Contradictory or malformed evidence in a successful
  /// description is hardware evidence rather than something to use
  /// best-effort.
  mutating func describeFastChannel(
    protocolID: UInt8, describeMessage: UInt8, domain: UInt32, message: UInt8,
    selector: UInt32? = nil, expectedBytes: UInt64, mapping: SCMIFastChannelMemoryMapping,
    allowsDoorbell: Bool = true, alignment: UInt64 = 4, what: String
  ) throws(DriverError) -> SCMIFastChannel? {
    guard let messageAttributes = try channel.messageAttributes(
      protocolID, message, "the message attributes of " + what), messageAttributes & 1 != 0
    else { return nil }

    let answer: [UInt32]
    do throws(DriverError) {
      var parameters = [domain, UInt32(message)]
      if let selector { parameters.append(selector) }
      answer = try channel.call(
        protocolID, describeMessage, parameters, atLeast: 11,
        "describing " + what)
    } catch {
      // The describe command is optional evidence for an optimization, so
      // its exact not-supported refusal leaves the ordinary command path
      // intact. Domain, CPL and message evidence has already been validated
      // before this call; a not-found or bad-parameter refusal contradicting
      // that evidence is not another form of absence.
      switch error {
      case .unsupported(_): return nil
      default: throw error
      }
    }
    guard answer.count == 11 else {
      throw .hardware(UInt32(answer.count), "the platform's fastchannel description is not exact")
    }
    let attributes = answer[0]
    // Bits zero through two are the doorbell-present flag and width. The
    // rest is reserved in the versions implemented here.
    guard attributes & 0xffff_fff8 == 0 else {
      throw .hardware(attributes, "the platform's fastchannel attributes have reserved bits")
    }
    guard allowsDoorbell || attributes & 1 == 0 else {
      throw .hardware(attributes, "the platform's read fastchannel claims a doorbell")
    }
    let rateLimit = answer[1]
    guard rateLimit & 0xfff0_0000 == 0 else {
      throw .hardware(rateLimit, "the platform's fastchannel rate limit has reserved bits")
    }
    let channelAddress = UInt64(answer[2]) | UInt64(answer[3]) << 32
    let channelBytes = UInt64(answer[4])
    guard channelBytes == expectedBytes, channelAddress % alignment == 0 else {
      throw .hardware(
        UInt32(truncatingIfNeeded: channelBytes),
        "the platform's fastchannel memory is not the operation's exact shape")
    }
    guard let channelMemory = try mapping.map(channelAddress, channelBytes).get(),
      channelMemory.byteCount >= channelBytes
    else { return nil }

    var doorbell: SCMIFastChannelDoorbell?
    if attributes & 1 != 0 {
      let width = try SCMIPlatform.fastChannelDoorbellWidth(attributes)
      let widthMask = width == .u64 ? UInt64.max : (UInt64(1) << (width.rawValue * 8)) - 1
      let doorbellAddress = UInt64(answer[5]) | UInt64(answer[6]) << 32
      let setMask = UInt64(answer[7]) | UInt64(answer[8]) << 32
      let preserveMask = UInt64(answer[9]) | UInt64(answer[10]) << 32
      guard doorbellAddress % width.rawValue == 0,
        setMask & ~widthMask == 0, preserveMask & ~widthMask == 0
      else {
        throw .hardware(attributes, "the platform's fastchannel doorbell description is invalid")
      }
      guard let doorbellMemory = try mapping.map(doorbellAddress, width.rawValue).get(),
        doorbellMemory.byteCount >= width.rawValue
      else { return nil }
      doorbell = SCMIFastChannelDoorbell(
        memory: doorbellMemory, width: width, setMask: setMask, preserveMask: preserveMask)
    }
    return SCMIFastChannel(
      memory: channelMemory, doorbell: doorbell, rateLimitMicroseconds: rateLimit)
  }
}
