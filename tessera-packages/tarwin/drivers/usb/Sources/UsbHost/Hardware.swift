import TarwinDeviceKit

// What the xHCI driver needs from its DeviceSlot besides the register block:
// memory the controller can reach by DMA, and a way to let time pass.

/// DMA memory mapped for the controller. Addresses are device addresses
/// (IOVAs in the slot's IOMMU domain).
public protocol UsbDmaMemory: AnyObject {
  /// Zeroed, page-aligned memory, contiguous in device address space.
  func allocate(bytes: Int) -> Result<UInt64, DriverError>
  func release(_ address: UInt64, bytes: Int)
  func read(_ address: UInt64, count: Int) -> Result<[UInt8], DriverError>
  func write(_ address: UInt64, _ bytes: [UInt8]) -> Result<Void, DriverError>
}

public protocol UsbDelay: AnyObject {
  /// Returns after at least this long has passed for the device.
  func wait(microseconds: UInt64)
}

/// One transfer request block: four little-endian words.
struct TRB {
  var parameter: UInt64 = 0
  var status: UInt32 = 0
  var control: UInt32 = 0

  var type: UInt32 { control >> 10 & 0x3f }
  var bytes: [UInt8] {
    var out = [UInt8]()
    out.reserveCapacity(16)
    for shift in stride(from: 0, to: 64, by: 8) { out.append(UInt8(truncatingIfNeeded: parameter >> UInt64(shift))) }
    for shift in stride(from: 0, to: 32, by: 8) { out.append(UInt8(truncatingIfNeeded: status >> UInt32(shift))) }
    for shift in stride(from: 0, to: 32, by: 8) { out.append(UInt8(truncatingIfNeeded: control >> UInt32(shift))) }
    return out
  }
  init() {}
  init(parameter: UInt64 = 0, status: UInt32 = 0, type: UInt32, flags: UInt32 = 0) {
    self.parameter = parameter
    self.status = status
    control = type << 10 | flags
  }
  init(bytes: [UInt8]) {
    parameter = le64(bytes, 0)
    status = le32(bytes, 8)
    control = le32(bytes, 12)
  }
}

enum TRBType {
  static let normal: UInt32 = 1
  static let setup: UInt32 = 2
  static let data: UInt32 = 3
  static let status: UInt32 = 4
  static let link: UInt32 = 6
  static let enableSlot: UInt32 = 9
  static let disableSlot: UInt32 = 10
  static let addressDevice: UInt32 = 11
  static let configureEndpoint: UInt32 = 12
  static let evaluateContext: UInt32 = 13
  static let resetEndpoint: UInt32 = 14
  static let stopEndpoint: UInt32 = 15
  static let setDequeue: UInt32 = 16
  static let transferEvent: UInt32 = 32
  static let commandCompletion: UInt32 = 33
  static let portStatusChange: UInt32 = 34
  static let frameWrap: UInt32 = 39
}

enum Completion {
  static let success: UInt32 = 1
  static let babble: UInt32 = 3
  static let bandwidth: UInt32 = 8
  static let transaction: UInt32 = 4
  static let stall: UInt32 = 6
  static let shortPacket: UInt32 = 13
  static let stopped: UInt32 = 26
  static let stoppedLengthInvalid: UInt32 = 27
}

@inline(__always) func le32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
  UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16
    | UInt32(bytes[offset + 3]) << 24
}
@inline(__always) func le64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
  UInt64(le32(bytes, offset)) | UInt64(le32(bytes, offset + 4)) << 32
}
func words(_ values: [UInt32]) -> [UInt8] {
  var out = [UInt8]()
  out.reserveCapacity(values.count * 4)
  for value in values {
    for shift in stride(from: 0, to: 32, by: 8) { out.append(UInt8(truncatingIfNeeded: value >> UInt32(shift))) }
  }
  return out
}

/// A producer ring of one page: 255 usable TRBs and a link back to the start.
struct ProducerRing {
  static let bytes = 4096
  static let slots = bytes / 16 - 1
  let base: UInt64
  private(set) var index = 0
  private(set) var cycle: UInt32 = 1
  /// TRBs written that the controller has not retired.
  var outstanding = 0

  init(base: UInt64) { self.base = base }
  var enqueueAddress: UInt64 { base + UInt64(index * 16) }
  /// Room for a run of `count` TRBs, always leaving the consumer one behind.
  func hasRoom(_ count: Int) -> Bool { outstanding + count < Self.slots - 1 }

  /// Writes `trb` with the ring's cycle bit and returns its address. `chain`
  /// marks a link TRB that falls inside a multi-TRB run.
  mutating func push(_ trb: TRB, chain: Bool, memory: any UsbDmaMemory) throws(DriverError)
    -> UInt64
  {
    let address = enqueueAddress
    var trb = trb
    trb.control = trb.control & ~1 | cycle
    try memory.write(address, trb.bytes).get()
    index += 1
    outstanding += 1
    if index == Self.slots {
      // Hand the link TRB over with the current cycle, toggling for the wrap.
      let link = TRB(
        parameter: base, type: TRBType.link, flags: cycle | 1 << 1 | (chain ? 1 << 4 : 0))
      try memory.write(base + UInt64(index * 16), link.bytes).get()
      index = 0
      cycle ^= 1
    }
    return address
  }
}
