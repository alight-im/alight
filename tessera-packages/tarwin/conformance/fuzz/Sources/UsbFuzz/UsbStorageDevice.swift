import USBMassStorage

/// A bulk-only mass storage device as the harness plays it (USB Mass Storage
/// Class Bulk-Only Transport 1.0; SCSI SPC-4 and SBC-3 for the commands). It
/// answers honestly from a configuration the input chose, except at the
/// transport calls the input names, where it lies. It keeps its own account
/// of what the host did and of every rule the host broke.
final class UsbStorageDevice: USBStoragePipes {
  struct Shape {
    var input: UInt8 = 0x81
    var output: UInt8 = 0x02
    var interface: UInt8 = 0
    /// What Get Max LUN answers; nil is a STALL, which means one unit.
    var maxLUN: UInt8? = 0
    var lastBlock: UInt64 = 2047
    var blockBytes: UInt32 = 512
    var writeProtected = false
    var forceUnitAccess = true
    var version: UInt8 = 6
    var peripheral: UInt8 = 0
    var additionalLength: UInt8 = 31
    var modeLength: UInt8 = 3
    var unitAttention = false
    var notReady = false
    var unmap = true
    var maxUnmapBlocks: UInt32 = 1 << 16
    var stallsFailedData = false
    var salt: UInt8 = 0
  }

  enum Lie: UInt8 {
    case fail = 0, stall, short, long, garbage, statusTag, statusSignature, statusCode
    case statusResidue, statusLength
  }

  struct Command: Equatable {
    var opcode: UInt8
    var lba: UInt64 = 0
    var blocks: UInt32 = 0
    var fua = false
    var declared = 0
    var received: [UInt8] = []
    var sent: [UInt8] = []
    /// The status wrapper as the host saw it: 13 bytes, the right tag,
    /// status 0 and no residue.
    var clean = false
  }

  private enum Phase {
    case command
    case dataIn([UInt8], status: UInt8)
    case dataOut(status: UInt8)
    case status(UInt8, residue: UInt32)
  }

  let shape: Shape
  let lun: UInt8
  /// Ordinal of a transport call → the lie told there.
  var lies: [Int: (Lie, UInt32)] = [:]

  private(set) var calls = 0
  private(set) var failures: Set<String> = []
  private(set) var edges: Set<String> = []
  private(set) var commands: [Command] = []
  private(set) var written: [UInt64: [UInt8]] = [:]
  private(set) var unmapped: [(UInt64, UInt32)] = []
  /// The last answers the host could have built its view of the disk from.
  private(set) var capacity10: [UInt8]?
  private(set) var capacity16: [UInt8]?
  private(set) var modeHeader: [UInt8]?
  private(set) var provisioningPage: [UInt8]?
  private(set) var limitsPage: [UInt8]?

  private var phase = Phase.command
  private var tag: UInt32 = 0
  private var lastTag: UInt32?
  private var haltedIn = false
  private var haltedOut = false
  private var statusStalls = 0
  private var senseKey: UInt8 = 0
  private var attention: Bool
  /// The host and the device no longer agree on the phase: only reset
  /// recovery (Bulk-Only Transport section 5.3.4) puts them back.
  private var lost = false
  private var recovery = 0  // 1 after the reset, 2 after one halt cleared, 3 after both

  init(shape: Shape, lun: UInt8) {
    self.shape = shape
    self.lun = lun
    attention = shape.unitAttention
  }

  private func fail(_ name: String) { failures.insert(name) }

  private func lie() -> (Lie, UInt32)? {
    defer { calls += 1 }
    guard let lie = lies[calls] else { return nil }
    edges.insert("lie:\(lie.0)")
    return lie
  }

  /// What an unwritten block holds.
  func pattern(_ lba: UInt64, _ count: Int) -> [UInt8] {
    let size = Int(shape.blockBytes)
    var bytes = [UInt8](repeating: 0, count: count * size)
    for block in 0..<count {
      let number = lba &+ UInt64(block)
      if let stored = written[number], stored.count == size {
        bytes.replaceSubrange(block * size..<(block + 1) * size, with: stored)
        continue
      }
      let seed = UInt8(truncatingIfNeeded: number &* 31) &+ shape.salt
      for index in 0..<size {
        bytes[block * size + index] = seed &+ UInt8(truncatingIfNeeded: index &* 7)
      }
    }
    return bytes
  }

  // MARK: Control requests

  func getMaxLUN(interface: UInt8) throws -> UInt8? {
    if interface != shape.interface { fail("request-to-other-interface") }
    if let (kind, _) = lie(), kind == .fail { throw StorageError.transport }
    return shape.maxLUN
  }

  func massStorageReset(interface: UInt8) throws {
    if interface != shape.interface { fail("request-to-other-interface") }
    if let (kind, _) = lie(), kind == .fail || kind == .stall { throw StorageError.transport }
    edges.insert("reset-recovery")
    phase = .command
    statusStalls = 0
    recovery = 1
  }

  func clearHalt(_ endpoint: UInt8) throws {
    guard endpoint == shape.input || endpoint == shape.output else {
      fail("transfer-on-other-endpoint")
      return
    }
    if let (kind, _) = lie(), kind == .fail || kind == .stall { throw StorageError.transport }
    if lost {
      // Inside reset recovery the halts are cleared after the reset.
      guard recovery >= 1 else { return }
      recovery += 1
      if endpoint == shape.input { haltedIn = false } else { haltedOut = false }
      if recovery >= 3 { lost = false }
      return
    }
    if endpoint == shape.input { haltedIn = false } else { haltedOut = false }
  }

  // MARK: Bulk pipes

  func bulkOut(_ endpoint: UInt8, bytes: [UInt8]) throws -> (sent: Int, stalled: Bool) {
    guard endpoint == shape.output else {
      fail("transfer-on-other-endpoint")
      return (0, false)
    }
    let told = lie()
    if haltedOut, !lost { fail("transfer-on-halted-endpoint") }
    if let (kind, _) = told, kind == .fail {
      lost = true
      recovery = 0
      throw StorageError.transport
    }
    switch phase {
    case .command:
      if lost {
        fail("command-without-reset-recovery")
        lost = false
      }
      if let (kind, _) = told, kind == .stall {
        // A device that did not take the wrapper halts both pipes until
        // reset recovery (section 6.6.1).
        haltedIn = true
        haltedOut = true
        lost = true
        recovery = 0
        return (0, true)
      }
      accept(wrapper: bytes)
      if let (kind, argument) = told, kind == .long { return (31 + 1 + Int(argument % 64), false) }
      if let (kind, argument) = told, kind == .short {
        lost = true
        recovery = 0
        phase = .command
        return (Int(argument % 31), false)
      }
      return (31, false)
    case .dataOut(let status):
      var command = commands[commands.count - 1]
      if bytes.count != command.declared { fail("data-phase-differs-from-wrapper") }
      var taken = bytes.count
      var stalled = false
      var code = status
      if let (kind, argument) = told {
        switch kind {
        case .stall, .short:
          taken = bytes.isEmpty ? 0 : Int(argument) % bytes.count
          stalled = kind == .stall
          haltedOut = stalled
          code = 1
          senseKey = 4
        case .long: taken = bytes.count + 1 + Int(argument % 64)
        default: break
        }
      }
      command.received = Array(bytes.prefix(taken))
      commands[commands.count - 1] = command
      if code == 0, taken >= bytes.count { apply(command) }
      // A short count with a wrapper that claims everything arrived is the
      // lie; a stall is reported honestly.
      phase = .status(code, residue: stalled ? UInt32(max(0, command.declared - taken)) : 0)
      return (taken, stalled)
    case .dataIn, .status:
      fail("data-phase-differs-from-wrapper")
      lost = true
      recovery = 0
      return (0, false)
    }
  }

  func bulkIn(_ endpoint: UInt8, count: Int) throws -> (bytes: [UInt8], stalled: Bool) {
    guard endpoint == shape.input else {
      fail("transfer-on-other-endpoint")
      return ([], false)
    }
    let told = lie()
    if haltedIn, !lost { fail("transfer-on-halted-endpoint") }
    if let (kind, _) = told, kind == .fail {
      lost = true
      recovery = 0
      throw StorageError.transport
    }
    switch phase {
    case .command, .dataOut:
      fail("bulk-in-without-command")
      return ([], false)
    case .dataIn(var data, let status):
      var command = commands[commands.count - 1]
      if count != command.declared { fail("data-phase-differs-from-wrapper") }
      if data.count > count { data.removeSubrange(count...) }
      var stalled = false
      var residue = UInt32(max(0, command.declared - data.count))
      if shape.stallsFailedData, status != 0, told == nil {
        stalled = true
        haltedIn = true
        edges.insert("data-stalled-on-failure")
      }
      if let (kind, argument) = told {
        switch kind {
        case .stall:
          data.removeSubrange((data.isEmpty ? 0 : Int(argument) % data.count)...)
          stalled = true
          haltedIn = true
          residue = UInt32(max(0, command.declared - data.count))
        case .short:
          // Fewer bytes than the wrapper will account for.
          if !data.isEmpty { data.removeSubrange((Int(argument) % data.count)...) }
        case .long:
          data += [UInt8](repeating: 0xa5, count: count - data.count + 1 + Int(argument % 64))
        case .garbage:
          if !data.isEmpty {
            let at = Int(argument >> 8) % data.count
            data[at] ^= UInt8(truncatingIfNeeded: argument) | 1
          }
        default: break
        }
      }
      command.sent = data
      commands[commands.count - 1] = command
      remember(command)
      phase = .status(status, residue: residue)
      return (data, stalled)
    case .status(let status, let residue):
      if count != 13 { fail("status-read-with-wrong-length") }
      if let (kind, _) = told, kind == .stall {
        haltedIn = true
        statusStalls += 1
        if statusStalls >= 2 {
          lost = true
          recovery = 0
        }
        return ([], true)
      }
      var wrapper: [UInt8] = [0x55, 0x53, 0x42, 0x53]
      for shift in stride(from: 0, to: 32, by: 8) { wrapper.append(UInt8(truncatingIfNeeded: tag >> shift)) }
      for shift in stride(from: 0, to: 32, by: 8) {
        wrapper.append(UInt8(truncatingIfNeeded: residue >> shift))
      }
      wrapper.append(status)
      var valid = true
      if let (kind, argument) = told {
        switch kind {
        case .statusTag:
          wrapper[4 + Int(argument % 4)] ^= UInt8(truncatingIfNeeded: argument >> 8) | 1
          valid = false
        case .statusSignature:
          wrapper[Int(argument % 4)] ^= UInt8(truncatingIfNeeded: argument >> 8) | 1
          valid = false
        case .statusCode:
          wrapper[12] = UInt8(truncatingIfNeeded: argument)
          valid = wrapper[12] <= 1
        case .statusResidue:
          for index in 0..<4 { wrapper[8 + index] = UInt8(truncatingIfNeeded: argument >> (8 * index)) }
        case .statusLength:
          if argument & 1 == 0 { wrapper.removeLast() } else { wrapper.append(0) }
          valid = false
        case .short:
          wrapper.removeSubrange((Int(argument) % 13)...)
          valid = false
        case .long:
          wrapper += [UInt8](repeating: 0, count: 1 + Int(argument % 64))
          valid = false
        default: break
        }
      }
      statusStalls = 0
      phase = .command
      if !valid {
        // Not a valid wrapper, or a phase error: reset recovery is owed
        // (sections 6.3 and 6.6.1 with 5.3.4).
        lost = true
        recovery = 0
      }
      let clean =
        valid && wrapper.count == 13 && wrapper[12] == 0
        && wrapper[8..<12].allSatisfy { $0 == 0 }
      commands[commands.count - 1].clean = clean
      return (wrapper, false)
    }
  }

  // MARK: Commands

  private func accept(wrapper bytes: [UInt8]) {
    func long(_ at: Int) -> UInt32 {
      (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << UInt32(8 * $1) }
    }
    // Section 5.1: 31 bytes, the signature, a unit that exists, a command
    // of one to sixteen bytes, reserved bits zero.
    guard bytes.count == 31, Array(bytes[0..<4]) == [0x55, 0x53, 0x42, 0x43], bytes[12] & 0x7f == 0,
      bytes[13] == lun, (1...16).contains(bytes[14])
    else {
      fail("invalid-command-wrapper")
      commands.append(Command(opcode: 0xff))
      phase = .status(1, residue: 0)
      return
    }
    tag = long(4)
    if tag == lastTag { fail("command-tag-repeated") }
    lastTag = tag
    let declared = Int(long(8))
    let toHost = bytes[12] & 0x80 != 0
    let block = Array(bytes[15..<15 + Int(bytes[14])])
    if bytes[15 + Int(bytes[14])..<31].contains(where: { $0 != 0 }) { fail("invalid-command-wrapper") }
    if declared > 1 << 20 { fail("transfer-over-driver-limit") }
    var command = Command(opcode: block[0], declared: declared)
    func big(_ at: Int, _ count: Int) -> UInt64 {
      (0..<count).reduce(UInt64(0)) { $0 << 8 | UInt64(at + $1 < block.count ? block[at + $1] : 0) }
    }
    func answer(_ data: [UInt8], allocation: Int) {
      guard toHost || declared == 0 else {
        fail("data-direction-differs-from-command")
        phase = .status(2, residue: 0)
        return
      }
      phase =
        declared == 0
        ? .status(0, residue: 0) : .dataIn(Array(data.prefix(min(allocation, declared))), status: 0)
    }
    func refuse(_ key: UInt8) {
      senseKey = key
      phase =
        declared == 0
        ? .status(1, residue: 0)
        : toHost ? .dataIn([], status: 1) : .dataOut(status: 1)
    }
    let size = UInt64(shape.blockBytes)
    let blocks = shape.lastBlock &+ 1
    switch block[0] {
    case 0x00:
      if attention {
        attention = false
        refuse(6)
      } else if shape.notReady {
        refuse(2)
      } else {
        phase = .status(0, residue: 0)
      }
    case 0x03:
      var sense = [UInt8](repeating: 0, count: 18)
      sense[0] = 0x70
      sense[2] = senseKey
      sense[7] = 10
      senseKey = 0
      answer(sense, allocation: Int(big(4, 1)))
    case 0x12:
      if block.count > 1, block[1] & 1 != 0 {
        guard shape.unmap else {
          refuse(5)
          break
        }
        switch block[2] {
        case 0x00: answer([0, 0, 0, 3, 0, 0xb0, 0xb2], allocation: Int(big(3, 2)))
        case 0xb0:
          var page = [UInt8](repeating: 0, count: 64)
          page[1] = 0xb0
          page[3] = 60
          for index in 0..<4 {
            page[20 + index] = UInt8(truncatingIfNeeded: shape.maxUnmapBlocks >> UInt32(8 * (3 - index)))
          }
          page[27] = 1
          answer(page, allocation: Int(big(3, 2)))
        case 0xb2: answer([0, 0xb2, 0, 4, 0, 0x80, 0, 0], allocation: Int(big(3, 2)))
        default: refuse(5)
        }
      } else {
        var inquiry = [UInt8](repeating: 0x20, count: 36)
        inquiry[0] = shape.peripheral
        inquiry[1] = 0x80
        inquiry[2] = shape.version
        inquiry[3] = 2
        inquiry[4] = shape.additionalLength
        answer(inquiry, allocation: Int(big(4, 1)))
      }
    case 0x1a:
      let flags: UInt8 = (shape.writeProtected ? 0x80 : 0) | (shape.forceUnitAccess ? 0x10 : 0)
      answer([shape.modeLength, 0, flags, 0], allocation: Int(big(4, 1)))
    case 0x25:
      let last = UInt32(truncatingIfNeeded: min(shape.lastBlock, UInt64(UInt32.max)))
      answer(
        (0..<4).map { UInt8(truncatingIfNeeded: last >> UInt32(8 * (3 - $0))) }
          + (0..<4).map { UInt8(truncatingIfNeeded: shape.blockBytes >> UInt32(8 * (3 - $0))) },
        allocation: 8)
    case 0x9e:
      var data = [UInt8](repeating: 0, count: 32)
      for index in 0..<8 {
        data[index] = UInt8(truncatingIfNeeded: shape.lastBlock >> UInt64(8 * (7 - index)))
      }
      for index in 0..<4 {
        data[8 + index] = UInt8(truncatingIfNeeded: shape.blockBytes >> UInt32(8 * (3 - index)))
      }
      answer(data, allocation: Int(big(10, 4)))
    case 0x28, 0x88, 0x2a, 0x8a:
      let wide = block[0] & 0x80 != 0
      let write = block[0] & 0x0f == 0x0a
      command.lba = wide ? big(2, 8) : big(2, 4)
      command.blocks = UInt32(truncatingIfNeeded: wide ? big(10, 4) : big(7, 2))
      command.fua = block.count > 1 && block[1] & 8 != 0
      let inside =
        command.blocks != 0 && size != 0 && command.lba < blocks
        && UInt64(command.blocks) <= blocks - command.lba
      if !inside { fail("transfer-outside-reported-capacity") }
      if UInt64(declared) != UInt64(command.blocks) &* size {
        fail("transfer-length-differs-from-blocks")
      }
      if write == toHost { fail("data-direction-differs-from-command") }
      if write, shape.writeProtected { fail("write-to-protected-disk") }
      if command.fua, !shape.forceUnitAccess { fail("forced-access-not-offered") }
      guard inside, UInt64(declared) == UInt64(command.blocks) &* size, write != toHost,
        declared <= 1 << 20, !(write && shape.writeProtected)
      else {
        refuse(write && shape.writeProtected ? 7 : 5)
        break
      }
      phase =
        write ? .dataOut(status: 0) : .dataIn(pattern(command.lba, Int(command.blocks)), status: 0)
    case 0x35:
      phase = .status(0, residue: 0)
    case 0x42:
      if shape.writeProtected { fail("write-to-protected-disk") }
      if !shape.unmap { fail("unmap-not-offered") }
      guard shape.unmap, !toHost, declared > 0 else {
        refuse(5)
        break
      }
      phase = .dataOut(status: 0)
    default:
      fail("command-outside-the-driver-set")
      refuse(5)
    }
    commands.append(command)
  }

  private func apply(_ command: Command) {
    let size = Int(shape.blockBytes)
    switch command.opcode {
    case 0x2a, 0x8a:
      guard command.received.count == Int(command.blocks) * size else { return }
      for block in 0..<Int(command.blocks) {
        written[command.lba + UInt64(block)] = Array(
          command.received[block * size..<(block + 1) * size])
      }
    case 0x42:
      // SBC-3 section 5.28: an eight-byte header, then sixteen-byte
      // descriptors of address and count.
      let list = command.received
      guard list.count >= 8 else {
        fail("unmap-list-malformed")
        return
      }
      let dataLength = Int(list[0]) << 8 | Int(list[1])
      let descriptors = Int(list[2]) << 8 | Int(list[3])
      guard dataLength == list.count - 2, descriptors == list.count - 8, descriptors % 16 == 0 else {
        fail("unmap-list-malformed")
        return
      }
      for at in stride(from: 8, to: list.count, by: 16) {
        let lba = (0..<8).reduce(UInt64(0)) { $0 << 8 | UInt64(list[at + $1]) }
        let count = (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(list[at + 8 + $1]) }
        let blocks = shape.lastBlock &+ 1
        if count > shape.maxUnmapBlocks || lba >= blocks || UInt64(count) > blocks - lba {
          fail("unmap-outside-offer")
        }
        unmapped.append((lba, count))
      }
    default: break
    }
  }

  private func remember(_ command: Command) {
    switch command.opcode {
    case 0x25: capacity10 = command.sent
    case 0x9e: capacity16 = command.sent
    case 0x1a: modeHeader = command.sent
    default: break
    }
    if command.opcode == 0x12, command.sent.count >= 2, command.declared == 255 {
      if command.sent[1] == 0xb2 { provisioningPage = command.sent }
      if command.sent[1] == 0xb0 { limitsPage = command.sent }
    }
  }

  func drainFailures() -> Set<String> { failures }
  func drainEdges() -> Set<String> { edges }
}
