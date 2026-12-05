import TarwinDeviceKit
import UsbSimulation

// The adapter's own 802.3 frame check arithmetic, deliberately not shared
// with the driver whose blocks it judges.
private func ethernetFrameCheck(_ bytes: ArraySlice<UInt8>) -> UInt32 {
  var check: UInt32 = 0xffff_ffff
  for byte in bytes {
    check ^= UInt32(byte)
    for _ in 0..<8 {
      check = check & 1 == 0 ? check >> 1 : (check >> 1) ^ 0xedb8_8320
    }
  }
  return check ^ 0xffff_ffff
}

private func checkedEthernetFrame(_ frame: [UInt8]) -> [UInt8] {
  var wire = frame
  if wire.count < 60 { wire.append(contentsOf: repeatElement(0, count: 60 - wire.count)) }
  let check = ethernetFrameCheck(wire[...])
  for shift in stride(from: 0, to: 32, by: 8) {
    wire.append(UInt8((check >> shift) & 0xff))
  }
  return wire
}

/// A USB Ethernet adapter for tests: a CDC ECM or NCM function as its
/// class specification describes one, written from that text and sharing
/// nothing with the driver. It checks what the host does against the class
/// rules and records each breach in `protocolErrors`.
///
/// The bus simulation moves whole transfers, so the adapter keeps the
/// packet rules itself: an OUT unit ends at a short or empty transfer, and
/// an IN unit that fills a transfer of whole packets is followed by an
/// empty one.
public final class SimulatedNetworkAdapter: SimulatedUsbDevice {
  public enum Model: Sendable { case ethernetControl, networkControl }

  public struct Options: Sendable {
    public var model = Model.networkControl
    public var address = "0A1B2C3D4E5F"
    public var maxSegmentBytes: UInt16 = 1514
    public var multicastFilters: UInt16 = 8
    /// NCM `bmNetworkCapabilities`.
    public var capabilities: UInt8 = 0b1_1011
    public var inMaxBytes: UInt32 = 32768
    public var outMaxBytes: UInt32 = 8192
    public var divisor: UInt16 = 4
    public var remainder: UInt16 = 2
    public var alignment: UInt16 = 4
    public var maxDatagrams: UInt16 = 0
    /// `bmNtbFormatsSupported`: bit zero NTB-16, bit one NTB-32.
    public var formats: UInt16 = 1
    /// Whether the control interface has a notification endpoint.
    public var notifies = true
    /// Whether the data interface has a setting without endpoints.
    public var idleSetting = true
    /// Whether the configuration advertises remote wakeup: a suspended
    /// adapter whose network speaks wakes the bus.
    public var remoteWake = false
    public init() {}
  }

  public let options: Options
  /// Ethernet frames the host sent, in order.
  public private(set) var sent: [[UInt8]] = []
  /// How many OUT units (frames or blocks) carried them.
  public private(set) var unitsTaken = 0
  /// The packet filter the host last set, and its multicast list.
  public private(set) var packetFilter: UInt16?
  public private(set) var multicast: [[UInt8]] = []
  /// The block size the host asked the adapter to keep to.
  public private(set) var inputBytes: UInt32
  public private(set) var datagramBytes: UInt16
  /// Whether the host selected the 32-bit transfer-block format.
  public private(set) var blockFormat32 = false
  /// Whether inbound blocks carry frame checks (NCM's CRC mode).
  public private(set) var frameChecks = false
  /// Every SET_NTB_FORMAT value the host sent since the function was last reset.
  public private(set) var formatSelections: [UInt16] = []
  /// Frames an NCM adapter puts in one block at most.
  public var framesPerBlock = 8
  /// Answer the next transfer on this endpoint with a stall.
  public var stallNext: Set<UInt8> = []
  /// Blocks to hand the host as they are, ahead of anything else.
  public var rawBlocks: [[UInt8]] = []

  private var incoming: [[UInt8]] = []
  private var incomingHead = 0
  private var notifications: [[UInt8]] = []
  private var partial: [UInt8] = []
  private var terminatorOwed = false
  private var sequence: UInt16 = 0
  private var lastSequence: UInt16?

  private let packetBytes = 512

  public init(_ options: Options = Options()) {
    self.options = options
    inputBytes = options.inMaxBytes
    datagramBytes = options.maxSegmentBytes
    let ncm = options.model == .networkControl
    var extra: [UInt8] = [5, 0x24, 0x00, 0x20, 0x01]  // Header, CDC 1.20
    extra += [5, 0x24, 0x06, 0, 1]  // Union: 0 controls 1
    extra += [
      13, 0x24, 0x0f, 4, 0, 0, 0, 0, UInt8(options.maxSegmentBytes & 0xff),
      UInt8(options.maxSegmentBytes >> 8), UInt8(options.multicastFilters & 0xff),
      UInt8(options.multicastFilters >> 8), 0,
    ]
    if ncm { extra += [6, 0x24, 0x1a, 0x00, 0x01, options.capabilities] }
    let control = SimulatedInterface(
      number: 0, alternate: 0, classCode: 2, subclass: ncm ? 0x0d : 0x06, interfaceProtocol: 0,
      endpoints: options.notifies
        ? [SimulatedEndpoint(address: 0x81, attributes: 3, maxPacket: 16, interval: 8)] : [],
      extra: extra)
    let pair = [
      SimulatedEndpoint(address: 0x82, attributes: 2, maxPacket: 512, interval: 0),
      SimulatedEndpoint(address: 0x02, attributes: 2, maxPacket: 512, interval: 0),
    ]
    let dataProtocol: UInt8 = ncm ? 1 : 0
    var interfaces = [control]
    if options.idleSetting {
      interfaces.append(
        SimulatedInterface(
          number: 1, alternate: 0, classCode: 0x0a, subclass: 0, interfaceProtocol: dataProtocol,
          endpoints: [], extra: []))
    }
    interfaces.append(
      SimulatedInterface(
        number: 1, alternate: options.idleSetting ? 1 : 0, classCode: 0x0a, subclass: 0,
        interfaceProtocol: dataProtocol, endpoints: pair, extra: []))
    super.init(
      speed: .high,
      configurations: [
        SimulatedConfiguration(
          attributes: options.remoteWake ? 0xa0 : 0x80, interfaces: interfaces)
      ])
    deviceClass = 2
    strings[4] = options.address
  }

  private var dataSetting: UInt8 { options.idleSetting ? 1 : 0 }
  private var dataActive: Bool { configuration != 0 && (alternates[1] ?? 0) == dataSetting }

  // MARK: What a test does to the adapter

  /// A frame arrives from the network; a suspended adapter armed for it
  /// wakes the bus.
  public func receive(_ frame: [UInt8]) {
    incoming.append(frame)
    signalWake()
  }
  /// Frames waiting for the host to take.
  public var framesWaiting: Int { incoming.count - incomingHead }

  public func linkChanged(connected: Bool) {
    notifications.append([0xa1, 0x00, connected ? 1 : 0, 0, 0, 0, 0, 0])
    // A link coming up or going down on a suspended network is a wakeup,
    // as the adapter's power management sees it.
    signalWake()
  }

  public func speedChanged(receive: UInt32, transmit: UInt32) {
    func four(_ value: UInt32) -> [UInt8] {
      [UInt8(value & 0xff), UInt8(value >> 8 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 24)]
    }
    // Sixteen bytes: one packet of the notification endpoint exactly.
    notifications.append([0xa1, 0x2a, 0, 0, 0, 0, 8, 0] + four(receive) + four(transmit))
  }

  // MARK: The device

  public override func reset() {
    super.reset()
    restoreDefaults()
  }

  private func restoreDefaults() {
    inputBytes = options.inMaxBytes
    datagramBytes = options.maxSegmentBytes
    blockFormat32 = false
    frameChecks = false
    formatSelections = []
    partial = []
    terminatorOwed = false
    lastSequence = nil
  }

  public override func interfaceChanged(_ interface: UInt8, alternate: UInt8) {
    guard interface == 1 else { return }
    // Selecting the setting without endpoints resets the function.
    if alternate != dataSetting { restoreDefaults() }
    partial = []
    terminatorOwed = false
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    guard setup.requestType & 0x7f == 0x21, setup.index == 0 else { return nil }
    let ncm = options.model == .networkControl
    let input = setup.requestType & 0x80 != 0
    func parameterChange() -> Bool {
      // NCM 1.0, 7.2: only while the data interface is in its idle setting.
      if options.idleSetting, dataActive {
        noteProtocolError("request \(setup.request) while the data interface carries frames")
        return false
      }
      return true
    }
    switch setup.request {
    case 0x40 where !input:
      guard !ncm || options.capabilities & 1 != 0 else { return .stall }
      let count = Int(setup.value)
      guard count <= Int(options.multicastFilters & 0x7fff), data.count == 6 * count else {
        noteProtocolError("a multicast filter list the adapter cannot hold")
        return .stall
      }
      multicast = (0..<count).map { Array(data[6 * $0..<6 * $0 + 6]) }
      for group in multicast where group[0] & 1 == 0 {
        noteProtocolError("a multicast filter that is not a group address")
      }
      return .ack
    case 0x43 where !input:
      guard !ncm || options.capabilities & 1 != 0 else { return .stall }
      guard setup.value & ~0x1f == 0, setup.length == 0 else {
        noteProtocolError("a packet filter with reserved bits")
        return .stall
      }
      packetFilter = setup.value
      return .ack
    case 0x80 where input && ncm:
      guard setup.length >= 28 else {
        noteProtocolError("block parameters asked for in \(setup.length) bytes")
        return .stall
      }
      func two(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xff), UInt8(value >> 8)] }
      func four(_ value: UInt32) -> [UInt8] { two(UInt16(value & 0xffff)) + two(UInt16(value >> 16)) }
      return .data(
        two(28) + two(options.formats) + four(options.inMaxBytes) + two(4) + two(0) + two(4) + two(0)
          + four(options.outMaxBytes) + two(options.divisor) + two(options.remainder)
          + two(options.alignment) + two(options.maxDatagrams))
    case 0x84 where !input && ncm:
      guard parameterChange() else { return .stall }
      guard setup.value == 0 && options.formats & 1 != 0
        || setup.value == 1 && options.formats & 2 != 0
      else { return .stall }
      blockFormat32 = setup.value == 1
      formatSelections.append(setup.value)
      return .ack
    case 0x86 where !input && ncm:
      guard parameterChange() else { return .stall }
      guard data.count == 4 else {
        noteProtocolError("a block input size of \(data.count) bytes")
        return .stall
      }
      let size = UInt32(data[0]) | UInt32(data[1]) << 8 | UInt32(data[2]) << 16 | UInt32(data[3]) << 24
      guard size >= 2048, size <= options.inMaxBytes else {
        noteProtocolError("a block input size out of range")
        return .stall
      }
      inputBytes = size
      return .ack
    case 0x87 where input && ncm:
      return .data([UInt8(datagramBytes & 0xff), UInt8(datagramBytes >> 8)])
    case 0x88 where !input && ncm:
      guard options.capabilities & 0b1000 != 0 else { return .stall }
      guard parameterChange() else { return .stall }
      guard data.count == 2 else { return .stall }
      let size = UInt16(data[0]) | UInt16(data[1]) << 8
      guard size >= 1514, size <= options.maxSegmentBytes else { return .stall }
      datagramBytes = size
      return .ack
    case 0x89 where input && ncm:
      guard options.capabilities & 0b1_0000 != 0 else { return .stall }
      return .data([frameChecks ? 1 : 0, 0])
    case 0x8a where !input && ncm:
      guard options.capabilities & 0b1_0000 != 0 else { return .stall }
      guard parameterChange() else { return .stall }
      guard setup.length == 0, setup.value <= 1 else {
        noteProtocolError("a frame-check mode that is not zero or one")
        return .stall
      }
      frameChecks = setup.value == 1
      return .ack
    default:
      return nil
    }
  }

  // MARK: Frames out of the host

  public override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x02 else { return .stall }
    guard dataActive else {
      noteProtocolError("frames sent before the data setting was selected")
      return .stall
    }
    if stallNext.remove(endpoint) != nil {
      partial = []
      return .stall
    }
    partial += data
    let whole = data.count % packetBytes == 0 && !data.isEmpty
    switch options.model {
    case .ethernetControl:
      // A frame of whole packets is not over until an empty one.
      if whole { return .ack }
      // An empty packet after a frame that failed ends nothing, and is ignored.
      if partial.isEmpty { return .ack }
      if partial.count < 14 || partial.count > Int(options.maxSegmentBytes) {
        noteProtocolError("an Ethernet frame of \(partial.count) bytes")
      } else {
        sent.append(partial)
      }
      unitsTaken += 1
    case .networkControl:
      if whole, partial.count < Int(options.outMaxBytes) { return .ack }
      if partial.isEmpty {
        noteProtocolError("an empty packet that ends nothing")
        return .ack
      }
      take(block: partial)
      unitsTaken += 1
    }
    partial = []
    return .ack
  }

  private func take(block: [UInt8]) {
    func two(_ at: Int) -> Int { Int(block[at]) | Int(block[at + 1]) << 8 }
    func four(_ at: Int) -> Int {
      Int(block[at]) | Int(block[at + 1]) << 8 | Int(block[at + 2]) << 16 | Int(block[at + 3]) << 24
    }
    func bad(_ reason: String) { noteProtocolError("block: \(reason)") }
    guard block.count <= Int(options.outMaxBytes) else { return bad("larger than the adapter takes") }
    let wide: Bool
    if block.count >= 12, Array(block[0..<4]) == Array("NCMH".utf8), two(4) == 12 {
      wide = false
    } else if block.count >= 16, Array(block[0..<4]) == Array("ncmh".utf8), two(4) == 16 {
      wide = true
    } else {
      return bad("no header")
    }
    guard wide == blockFormat32 else { return bad(wide ? "32-bit block before selection" : "16-bit block after selection") }
    let header = wide ? 16 : 12
    let length = wide ? four(8) : two(8)
    guard length == block.count else { return bad("length \(length) in \(block.count) bytes") }
    let sequence = UInt16(two(6))
    if let lastSequence, sequence != lastSequence &+ 1 { bad("sequence \(sequence) out of order") }
    lastSequence = sequence
    var table = wide ? four(12) : two(10)
    var count = 0
    var tables = 0
    while table != 0 {
      tables += 1
      guard tables <= 64 else { return bad("a table chain without end") }
      guard table % Int(options.alignment) == 0 else { return bad("table at \(table) misaligned") }
      let minimum = wide ? 32 : 16
      guard table >= header, table + minimum <= length else { return bad("table outside at \(table)") }
      let prefix = wide ? Array("ncm".utf8) : Array("NCM".utf8)
      guard Array(block[table..<table + 3]) == prefix,
        block[table + 3] == 0x30 || block[table + 3] == 0x31
      else { return bad("no table at \(table)") }
      let checked = block[table + 3] == 0x31
      let size = two(table + 4)
      guard size >= minimum, size % 4 == 0, table + size <= length else { return bad("table size \(size)") }
      var entry = table + (wide ? 16 : 8)
      var terminated = false
      let entryBytes = wide ? 8 : 4
      while entry + entryBytes <= table + size {
        let offset = wide ? four(entry) : two(entry)
        let bytes = wide ? four(entry + 4) : two(entry + 2)
        entry += entryBytes
        if offset == 0 || bytes == 0 {
          if offset != 0 || bytes != 0 { bad("a half-zero entry") }
          terminated = true
          break
        }
        guard offset >= header, offset + bytes <= length else { return bad("frame outside the block") }
        var frameBytes = bytes
        if checked {
          guard bytes >= 64, bytes - 4 <= Int(datagramBytes) else { return bad("checked frame of \(bytes) bytes") }
          frameBytes -= 4
          let stored = four(offset + frameBytes)
          guard stored == Int(ethernetFrameCheck(block[offset..<offset + frameBytes])) else {
            bad("bad frame check")
            continue
          }
        } else {
          guard bytes <= Int(datagramBytes) else { return bad("frame of \(bytes) bytes") }
        }
        guard bytes >= 14, (offset + 14) % Int(options.divisor) == Int(options.remainder) else {
          return bad("frame payload at \(offset + 14) misaligned")
        }
        count += 1
        sent.append(Array(block[offset..<offset + frameBytes]))
      }
      guard terminated else { return bad("table without terminator") }
      table = wide ? four(table + 8) : two(table + 6)
    }
    if count == 0 { bad("no frames") }
    if options.maxDatagrams != 0, count > Int(options.maxDatagrams) { bad("\(count) frames") }
  }

  // MARK: Frames into the host

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    if stallNext.remove(endpoint) != nil { return .stall }
    if endpoint == 0x81 {
      guard !notifications.isEmpty else { return .nak }
      return .data(notifications.removeFirst())
    }
    guard endpoint == 0x82 else { return .stall }
    guard dataActive else {
      noteProtocolError("frames asked for before the data setting was selected")
      return .stall
    }
    if terminatorOwed {
      terminatorOwed = false
      return .data([])
    }
    let unit: [UInt8]
    let largest: Int
    if !rawBlocks.isEmpty {
      unit = rawBlocks.removeFirst()
      largest = Int(inputBytes)
    } else {
      guard incomingHead < incoming.count else { return .nak }
      switch options.model {
      case .ethernetControl:
        unit = incoming[incomingHead]
        incomingHead += 1
        largest = Int.max
      case .networkControl:
        unit = nextBlock()
        largest = Int(inputBytes)
      }
      if incomingHead == incoming.count {
        incoming.removeAll(keepingCapacity: true)
        incomingHead = 0
      }
    }
    if unit.count > length {
      noteProtocolError("a transfer of \(length) bytes for a unit of \(unit.count)")
      return .data(unit)
    }
    // A unit of whole packets that fills the transfer, and is not the
    // largest block there is, ends with an empty packet the host has yet
    // to ask for.
    if unit.count == length, unit.count % packetBytes == 0, unit.count < largest {
      terminatorOwed = true
    }
    return .data(unit)
  }

  /// One block with as many waiting frames as fit, laid out the other way
  /// round from most hosts: the pointer table first, then the frames.
  private func nextBlock() -> [UInt8] {
    let wide = blockFormat32
    let header = wide ? 16 : 12
    let tableHeader = wide ? 16 : 8
    let entryBytes = wide ? 8 : 4
    var chosen: [[UInt8]] = []
    var size = header
    func layout(_ frames: [[UInt8]]) -> (offsets: [Int], total: Int) {
      var at = header + tableHeader + entryBytes * (frames.count + 1)
      var offsets: [Int] = []
      for frame in frames {
        // The driver's side of the alignment is the host's to choose; the
        // adapter keeps payloads on four-byte boundaries.
        while (at + 14) % 4 != 0 { at += 1 }
        offsets.append(at)
        at += frame.count
      }
      return (offsets, at)
    }
    while incomingHead < incoming.count, chosen.count < framesPerBlock {
      let frame = incoming[incomingHead]
      let wire = frameChecks ? checkedEthernetFrame(frame) : frame
      let next = layout(chosen + [wire])
      guard next.total <= Int(inputBytes) || chosen.isEmpty else { break }
      chosen.append(wire)
      incomingHead += 1
      size = next.total
    }
    let (offsets, total) = layout(chosen)
    var block = [UInt8](repeating: 0, count: max(total, size))
    func put16(_ at: Int, _ value: Int) {
      block[at] = UInt8(value & 0xff)
      block[at + 1] = UInt8(value >> 8 & 0xff)
    }
    func put32(_ at: Int, _ value: Int) {
      for shift in stride(from: 0, to: 32, by: 8) {
        block[at + shift / 8] = UInt8(truncatingIfNeeded: value >> shift)
      }
    }
    block.replaceSubrange(0..<4, with: Array((wide ? "ncmh" : "NCMH").utf8))
    put16(4, header)
    put16(6, Int(sequence))
    sequence &+= 1
    if wide {
      put32(8, block.count)
      put32(12, header)
    } else {
      put16(8, block.count)
      put16(10, header)
    }
    block.replaceSubrange(
      header..<header + 4,
      with: Array((wide ? (frameChecks ? "ncm1" : "ncm0") : (frameChecks ? "NCM1" : "NCM0")).utf8))
    put16(header + 4, tableHeader + entryBytes * (chosen.count + 1))
    for (index, frame) in chosen.enumerated() {
      let entry = header + tableHeader + entryBytes * index
      if wide {
        put32(entry, offsets[index])
        put32(entry + 4, frame.count)
      } else {
        put16(entry, offsets[index])
        put16(entry + 2, frame.count)
      }
      block.replaceSubrange(offsets[index]..<offsets[index] + frame.count, with: frame)
    }
    return block
  }
}
