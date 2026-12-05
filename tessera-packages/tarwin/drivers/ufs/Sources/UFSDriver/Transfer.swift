import TarwinBlockWire

/// DeviceKit supplies ordered BAR access and coherent, retained DMA mappings.
public protocol UFSAccess: AnyObject {
  var barBytes: UInt64 { get }
  func register(_ offset: UInt32) -> UInt32
  func setRegister(_ offset: UInt32, _ value: UInt32)
  func copyToDMA(_ address: UInt64, _ bytes: [UInt8]) -> Bool
  func copyFromDMA(_ address: UInt64, count: Int) -> [UInt8]?
  func acquire()
  func release()
  func nowNs() -> UInt64
  func pause()
}

public enum UFSError: Error, Equatable {
  case configuration, busy, timeout, device, malformed, command
}

/// The caller must keep the controller and DMA grants isolated until a
/// platform reset and domain drain. A thrown error is not a DMA completion.
public struct UFSStartupQuarantine: Error {
  public let cause: UFSError
  public let stopFailure: UFSError?
}

public struct UFSPages {
  let list: UInt64, command: UInt64
  /// One private 4 KiB command page per legacy transfer-request slot this
  /// composition can use, in slot order. `command` is slot zero's page.
  let commandSlots: [UInt64]
  /// `additionalCommandPages` supplies the pages of slots one and upward.
  /// With none the composition is exactly the original single-slot one.
  public init?(
    transferList: UInt64, command: UInt64, additionalCommandPages: [UInt64] = []
  ) {
    let commands = [command] + additionalCommandPages
    guard additionalCommandPages.count <= 31, transferList != 0,
      commands.allSatisfy({ $0 != 0 && $0 & 4095 == 0 }), transferList & 4095 == 0,
      Set(commands + [transferList]).count == commands.count + 1
    else { return nil }
    list = transferList
    self.command = command
    commandSlots = commands
  }
  func permits(_ a: UInt64, _ n: UInt64) -> Bool {
    guard a != 0, n != 0, n - 1 <= UInt64.max - a else { return false }
    return ([list] + commandSlots).allSatisfy { a >= $0 ? a - $0 >= 4096 : $0 - a >= n }
  }
}

extension Array where Element == UInt8 {
  func be(_ at: Int, _ count: Int) -> UInt64 {
    self[at..<at + count].reduce(0) { ($0 << 8) | UInt64($1) }
  }
  mutating func field(_ at: Int, _ value: UInt64, _ n: Int, big: Bool = false) {
    for i in 0..<n {
      self[at + (big ? n - 1 - i : i)] = UInt8(truncatingIfNeeded: value >> (8 * i))
    }
  }
}

enum Reg {
  static let cap: UInt32 = 0, version: UInt32 = 8, status: UInt32 = 0x20,
    interruptEnable: UInt32 = 0x24,
    host: UInt32 = 0x30, enable: UInt32 = 0x34, listBase: UInt32 = 0x50, bell: UInt32 = 0x58,
    run: UInt32 = 0x60,
    completed: UInt32 = 0x64, uic: UInt32 = 0x90
  // UIC error/link loss, device, UTP, controller, system bus or crypto fault.
  static let faults: UInt32 = 0x71884
}

/// Exclusively owns the supplied legacy transfer-request slots in
/// single-doorbell mode. A malformed completion or timeout permanently stops
/// reuse, including reuse of every command page. Flush ordering is enforced
/// one layer above by admitting no other work beside a flush.
final class Transfer {
  struct Active {
    let type: UInt8, lun: UInt8, bytes: UInt64, start: UInt64
  }
  let io: any UFSAccess, pages: UFSPages, timeoutNs: UInt64
  private var active: [Int: Active] = [:]
  private var slots: Int
  private(set) var stopped = false
  private(set) var claimed = false
  init(_ io: any UFSAccess, _ pages: UFSPages, _ timeout: UInt64) {
    self.io = io
    self.pages = pages
    timeoutNs = timeout
    slots = pages.commandSlots.count
  }
  private var slotMask: UInt32 {
    slots == 32 ? .max : (UInt32(1) << UInt32(slots)) - 1
  }
  private func commandPage(_ slot: Int) -> UInt64 { pages.commandSlots[slot] }
  /// Narrow the usable slots after discovery, while no command is live. A
  /// logical-unit queue depth of zero means the device permits the host's
  /// maximum, so zero is never passed here.
  func limitSlots(_ count: Int) {
    precondition(count > 0 && active.isEmpty)
    slots = min(slots, count)
  }
  func wait(_ probe: () -> Bool) throws {
    let start = io.nowNs()
    while true {
      if io.register(Reg.status) & Reg.faults != 0 { throw UFSError.device }
      if probe() { return }
      guard io.nowNs() &- start < timeoutNs else { throw UFSError.timeout }
      io.pause()
    }
  }
  func startLink() throws {
    let cap = io.register(Reg.cap)
    guard timeoutNs > 0, io.barBytes >= 0xa0, io.register(Reg.version) >> 8 == 4,
      cap & (1 << 29) == 0, io.register(Reg.enable) & 1 == 0
    else { throw UFSError.configuration }
    // CAP's low five bits are the zero-based number of legacy transfer
    // request slots. Use no more than the controller says it has, however
    // many command pages the composition supplied.
    slots = min(slots, Int(cap & 31) + 1)
    if cap & (1 << 24) == 0
      && (pages.commandSlots + [pages.list]).contains(where: { $0 > UInt32.max })
    {
      throw UFSError.configuration
    }
    claimed = true
    io.setRegister(Reg.enable, 1)
    try wait { io.register(Reg.enable) & 1 != 0 && io.register(Reg.host) & 8 != 0 }
    io.setRegister(Reg.interruptEnable, 0)
    io.setRegister(Reg.status, 1 << 10)
    for at: UInt32 in [0x94, 0x98, 0x9c] { io.setRegister(at, 0) }
    io.setRegister(Reg.uic, 0x16)
    try wait { io.register(Reg.status) & (1 << 10) != 0 }
    guard io.register(0x98) & 255 == 0, io.register(Reg.host) & 3 == 3, io.register(Reg.bell) == 0,
      io.register(Reg.run) & 1 == 0
    else { throw UFSError.device }
    io.setRegister(Reg.status, 1 << 10)
    io.setRegister(Reg.listBase, UInt32(truncatingIfNeeded: pages.list))
    io.setRegister(Reg.listBase + 4, UInt32(pages.list >> 32))
    io.setRegister(Reg.run, 1)
    try wait { io.register(Reg.run) & 1 == 1 }
  }
  @discardableResult
  func submit(_ req: [UInt8], expect: UInt8, spans: [BlockDmaVector] = []) throws -> Int {
    try post(req, expect: expect, spans: spans)
  }
  /// Publish one request on a free legacy slot and answer its slot number.
  /// Each slot owns an independent descriptor and command page, so completed
  /// work awaiting a client poll never serializes publication on the others.
  private func post(
    _ req: [UInt8], expect: UInt8, spans: [BlockDmaVector], controlData: [UInt8]? = nil
  ) throws -> Int {
    guard !stopped else { throw UFSError.device }
    guard active.count < slots else { throw UFSError.busy }
    // The transport assigns the task tag. In legacy slot mode a request's
    // tag is its slot, so concurrent commands can never share tag zero.
    guard req.count == 32, req[3] == 0, spans.count <= 32,
      controlData == nil || spans.isEmpty
    else {
      throw UFSError.configuration
    }
    guard io.register(Reg.status) & Reg.faults == 0,
      io.register(Reg.run) & 1 == 1, io.register(Reg.host) & 3 == 3
    else {
      stopped = true
      throw UFSError.device
    }
    let bell = io.register(Reg.bell), completed = io.register(Reg.completed)
    guard bell & ~slotMask == 0, completed & ~slotMask == 0 else {
      stopped = true
      throw UFSError.malformed
    }
    var chosen: Int?
    for slot in 0..<slots {
      let bit = UInt32(1) << UInt32(slot)
      if active[slot] != nil { continue }
      // The startup inventory was empty. A bit in a slot this driver never
      // published is foreign hardware evidence, never a slot to reuse.
      guard bell & bit == 0, completed & bit == 0 else {
        stopped = true
        throw UFSError.malformed
      }
      if chosen == nil { chosen = slot }
    }
    guard let slot = chosen else { throw UFSError.busy }
    let command = commandPage(slot)
    var wire = req
    wire[3] = UInt8(slot)
    var transferSpans = spans
    if let controlData {
      transferSpans = [
        BlockDmaVector(address: command + 2048, bytes: UInt32(controlData.count))
      ]
    }
    var desc = [UInt8](repeating: 0, count: 32)
    desc[3] = 0x11 | (wire[1] & 0x60) >> 4  // command type, interrupt, data direction
    desc[8] = 15
    desc.field(16, command, 8)
    desc.field(24, 128, 2)
    desc.field(26, 128, 2)  // 512-byte response at byte 512
    desc.field(28, UInt64(transferSpans.count), 2)
    desc.field(30, 256, 2)
    var prdt = [UInt8](repeating: 0, count: 16 * transferSpans.count)
    for (i, v) in transferSpans.enumerated() {
      guard v.address & 3 == 0, v.bytes & 3 == 0, v.bytes > 0, v.bytes <= 262144,
        controlData != nil
          ? transferSpans.count == 1 && v.address == command + 2048 && v.bytes <= 2048
          : pages.permits(v.address, UInt64(v.bytes)),
        io.register(Reg.cap) & (1 << 24) != 0 || v.address + UInt64(v.bytes - 1) <= UInt32.max
      else { throw UFSError.configuration }
      prdt.field(i * 16, v.address, 8)
      prdt.field(i * 16 + 12, UInt64(v.bytes - 1), 4)
    }
    if let controlData {
      guard io.copyToDMA(command + 2048, controlData) else { throw UFSError.configuration }
    }
    guard io.copyToDMA(command, wire),
      io.copyToDMA(command + 512, .init(repeating: 0, count: 512)),
      prdt.isEmpty || io.copyToDMA(command + 1024, prdt),
      io.copyToDMA(pages.list + UInt64(slot * 32), desc)
    else { throw UFSError.configuration }
    active[slot] = Active(type: expect, lun: req[2], bytes: wire.be(12, 4), start: io.nowNs())
    io.release()
    io.setRegister(Reg.bell, UInt32(1) << UInt32(slot))
    return slot
  }
  /// Poll every live legacy slot once. Completion order is hardware order
  /// as far as the register bits expose it; the block layer keys completions
  /// by request identifier rather than requiring submission order.
  func poll() throws -> (slot: Int, response: [UInt8])? {
    guard !stopped else { throw UFSError.device }
    guard !active.isEmpty else { return nil }
    guard io.register(Reg.status) & Reg.faults == 0, io.register(Reg.host) & 3 == 3,
      io.register(Reg.run) & 1 == 1
    else {
      stopped = true
      throw UFSError.device
    }
    let bell = io.register(Reg.bell), completed = io.register(Reg.completed)
    guard bell & ~slotMask == 0, completed & ~slotMask == 0 else {
      stopped = true
      throw UFSError.malformed
    }
    // The startup inventory was empty. Before trusting any completion,
    // every inactive slot must still be free of foreign hardware evidence.
    for slot in 0..<slots where active[slot] == nil {
      let bit = UInt32(1) << UInt32(slot)
      guard bell & bit == 0, completed & bit == 0 else {
        stopped = true
        throw UFSError.malformed
      }
    }
    var expired = false
    for slot in 0..<slots {
      guard let a = active[slot] else { continue }
      let bit = UInt32(1) << UInt32(slot)
      if bell & bit != 0 {
        if io.nowNs() &- a.start >= timeoutNs { expired = true }
        continue
      }
      guard completed & bit != 0 else {
        stopped = true
        throw UFSError.malformed
      }
      io.acquire()
      let command = commandPage(slot)
      guard let status = io.copyFromDMA(pages.list + UInt64(slot * 32) + 8, count: 4),
        status.count == 4, status[0] & 15 == 0,
        let r = io.copyFromDMA(command + 512, count: 512), r.count == 512, r[0] == a.type,
        r[2] == a.lun, r[3] == UInt8(slot),
        r[8] == 0, r.be(10, 2) <= 480,
        a.type != 0x20 || r.be(10, 2) == 0,
        a.type != 0x21 || validSCSIResponse(r, expectedBytes: a.bytes)
      else {
        stopped = true
        throw UFSError.malformed
      }
      active.removeValue(forKey: slot)
      io.setRegister(Reg.completed, bit)
      io.setRegister(Reg.status, 1)
      return (slot, r)
    }
    if expired {
      stopped = true
      throw UFSError.timeout
    }
    return nil
  }
  private func validSCSIResponse(_ r: [UInt8], expectedBytes: UInt64) -> Bool {
    let residual = r.be(12, 4)
    let flags = r[1] & 0x60
    // Underflow is a possible short command; overflow is never safe for
    // the bounded DMA grants advertised by this driver.
    guard flags == 0 && residual == 0 || flags == 0x20 && residual > 0 && residual <= expectedBytes,
      r[6] <= 1
    else { return false }
    switch r[7] {
    case 0x00, 0x02, 0x04, 0x08, 0x10, 0x14, 0x18, 0x22, 0x28, 0x30, 0x40: break
    default: return false
    }
    let length = r.be(10, 2)
    if length == 0 || length == 2 + r.be(32, 2) { return true }
    // Some targets reserve a zero-filled sense area even on GOOD, notably
    // the q35 reporting LU. It contains no sense bytes to interpret.
    return r[6] == 0 && r[7] == 0 && length >= 2
      && r[32..<(32 + Int(length))].allSatisfy { $0 == 0 }
  }
  func sync(_ req: [UInt8], expect: UInt8) throws -> [UInt8] {
    try submit(req, expect: expect)
    return try collect()
  }
  private func collect() throws -> [UInt8] {
    while true {
      if let answer = try poll() { return answer.response }
      io.pause()
    }
  }
  // Controller discovery reads into an otherwise unused slice of the private
  // command page of whichever slot carries the command, after the response
  // and every possible PRD entry.
  /// Data-out through the same private slice (UNMAP's parameter list). The
  /// exact bytes the device consumes are written before publication; no
  /// client buffer is mapped and nothing but the PRD byte count is readable.
  @discardableResult
  func submitControl(lun: UInt8, cdb: [UInt8], dataOut: [UInt8]) throws -> Int {
    guard !dataOut.isEmpty, dataOut.count <= 2048, dataOut.count & 3 == 0 else {
      throw UFSError.configuration
    }
    return try post(
      scsiRequest(lun: lun, cdb: cdb, bytes: UInt32(dataOut.count), read: false), expect: 0x21,
      spans: [], controlData: dataOut)
  }
  func readControl(lun: UInt8, cdb: [UInt8], bytes: UInt32) throws -> (
    response: [UInt8], data: [UInt8]
  ) {
    guard bytes > 0, bytes <= 2048, bytes & 3 == 0 else { throw UFSError.configuration }
    let slot = try post(
      scsiRequest(lun: lun, cdb: cdb, bytes: bytes, read: true), expect: 0x21,
      spans: [], controlData: [UInt8](repeating: 0, count: Int(bytes)))
    let response = try collect()
    let address = commandPage(slot) + 2048
    guard let data = io.copyFromDMA(address, count: Int(bytes)), data.count == Int(bytes) else {
      throw UFSError.device
    }
    return (response, data)
  }
  func stop() throws {
    guard !stopped, active.isEmpty else { throw UFSError.busy }
    stopped = true
    guard io.register(Reg.status) & Reg.faults == 0, io.register(Reg.bell) == 0,
      io.register(Reg.completed) == 0
    else { throw UFSError.device }
    io.setRegister(Reg.run, 0)
    try wait { io.register(Reg.run) & 1 == 0 && io.register(Reg.bell) == 0 }
    io.setRegister(Reg.enable, 0)
    try wait { io.register(Reg.enable) & 1 == 0 }
  }
}
