import TarwinDebugImage

// A model of a UFS boot device behind its host controller, written from the
// specifications and not from the driver: the host controller interface
// (JESD223: registers, the link commands, the single-doorbell transfer
// request list), the device's transport and SCSI commands (JESD220) and the
// link attributes a power mode change uses (UniPro). Like the other models
// it reaches memory only through `DumpRig.host`.

final class UfsModel: PolledDeviceAccess {
  let rig: DumpRig
  let registers: UInt64 = 0xf_c000_0000
  let unit: UInt8 = 2

  // What the hardware is.
  var blockShift: UInt64 = 12
  var singleDoorbell = true
  var wideAddresses = true
  var gone = false
  var neverEnables = false
  var devicePresent = true
  /// Link start-ups that fail before one succeeds.
  var linkStartUpFailures = 0
  var localMaxGear: UInt32 = 4
  var peerMaxGear: UInt32 = 3
  var lanes: UInt32 = 2
  var powerModeFails = false
  /// The controller's vendor link register must carry its unlock value
  /// before a power-mode change can succeed.
  var vendorSetupRequired = false
  /// Reads of fDeviceInit that still find it set.
  var initPolls = 2
  var raisesUnitAttention = true
  var unitEnabled: UInt8 = 1
  var writeProtect: UInt8 = 0
  /// Blocks of the unit before the ones the rig's disk holds.
  var blocksBefore: UInt64 = 0

  // Faults, counted in I/O commands (writes and cache synchronisations).
  var failAtCommand: Int?
  var silentAtCommand: Int?
  var fatalAtCommand: Int?
  /// The command that fails in the device with no SCSI status to say why.
  var targetFailureAtCommand: Int?

  // Controller and device state.
  var enabled = false
  var linkUp = false
  var gear: UInt32 = 0
  var powerModeResult: UInt32 = 0
  var attributes: [UInt32: UInt32] = [:]
  var interruptStatus: UInt32 = 0
  var dataLinkErrors: UInt32 = 0
  var listBase: UInt64 = 0
  var running = false
  var doorbell: UInt32 = 0
  var completed: UInt32 = 0
  var arguments: [UInt32] = [0, 0, 0]
  var initPollsLeft = 0
  var deviceReady = false
  var unitAttention = false
  var vendorLinkConfigured = false

  // What the test asks afterwards.
  var ioCommands = 0
  var writes = 0
  var flushes = 0
  var largestWrite: UInt64 = 0
  var stalled: UInt64 = 0
  var interruptsRequested = false
  var lowSpeedWrites = 0
  var longWrites = 0
  var linkStartUps = 0

  init(rig: DumpRig) { self.rig = rig }

  var blockBytes: UInt64 { 1 << blockShift }

  func stall(microseconds: UInt64) { stalled += microseconds }

  func load(_ address: UInt64, width: UInt8) -> UInt32 {
    if gone { return UInt32.max }
    guard width == 4 else { return 0 }
    switch address - registers {
    case 0x00: return 31 | (wideAddresses ? 1 << 24 : 0) | (singleDoorbell ? 0 : 1 << 29)
    case 0x08: return 0x400
    case 0x20: return interruptStatus
    case 0x30:
      let ready: UInt32 = enabled ? 1 << 1 | 1 << 2 | 1 << 3 : 0
      return (linkUp && devicePresent ? 1 : 0) | ready | powerModeResult << 8
    case 0x34: return enabled ? 1 : 0
    case 0x3c:
      let errors = dataLinkErrors
      dataLinkErrors = 0
      return errors
    case 0x50: return UInt32(truncatingIfNeeded: listBase)
    case 0x54: return UInt32(truncatingIfNeeded: listBase >> 32)
    case 0x58: return doorbell
    case 0x60: return running ? 1 : 0
    case 0x64: return completed
    case 0x94: return arguments[0]
    case 0x98: return arguments[1]
    case 0x9c: return arguments[2]
    default: return 0
    }
  }

  func store(_ address: UInt64, width: UInt8, _ value: UInt32) {
    if gone || width != 4 { return }
    switch address - registers {
    case 0x20: interruptStatus &= ~value
    case 0x24: if value != 0 { interruptsRequested = true }
    case 0x34:
      if value & 1 == 0 {
        // The controller, the link and, through the link, the device start
        // over.
        enabled = false
        linkUp = false
        gear = 0
        powerModeResult = 0
        attributes = [:]
        interruptStatus = 0
        running = false
        doorbell = 0
        completed = 0
        listBase = 0
        deviceReady = false
        initPollsLeft = 0
        vendorLinkConfigured = false
      } else if !neverEnables {
        enabled = true
      }
    case 0x50: listBase = listBase & ~0xffff_ffff | UInt64(value)
    case 0x54: listBase = listBase & 0xffff_ffff | UInt64(value) << 32
    case 0x58:
      guard enabled, running, linkUp, devicePresent else { return }
      doorbell |= value
      if doorbell & 1 != 0 { serve() }
    case 0x60: if enabled { running = value & 1 != 0 }
    case 0x64: completed &= ~value
    case 0x90: if enabled { link(value) }
    case 0x94: arguments[0] = value
    case 0x98: arguments[1] = value
    case 0x9c: arguments[2] = value
    case 0x100: vendorLinkConfigured = value == 0x755f_6c69
    default: break
    }
  }

  private func link(_ command: UInt32) {
    let attribute = arguments[0] >> 16
    var result: UInt32 = 0
    switch command {
    case 0x16:
      linkStartUps += 1
      if linkStartUpFailures > 0 {
        linkStartUpFailures -= 1
        result = 1
      } else {
        linkUp = true
        gear = 0
        unitAttention = raisesUnitAttention
      }
    case 0x01 where linkUp:
      switch attribute {
      case 0x1587: arguments[2] = localMaxGear
      case 0x1561, 0x1581: arguments[2] = lanes
      default: arguments[2] = attributes[attribute] ?? 0
      }
    case 0x03 where linkUp && devicePresent:
      arguments[2] = attribute == 0x1587 ? peerMaxGear : 0
    case 0x02 where linkUp:
      attributes[attribute] = arguments[2]
      if attribute == 0x1571 { changePowerMode(arguments[2]) }
    default: result = 1
    }
    arguments[1] = result
    interruptStatus |= 1 << 10
  }

  /// A change to fast mode goes through when what was configured is within
  /// what both ends can do.
  private func changePowerMode(_ mode: UInt32) {
    let txGear = attributes[0x1568] ?? 0
    let rxGear = attributes[0x1583] ?? 0
    let series = attributes[0x156a] ?? 0
    let possible =
      mode == 0x11 && !powerModeFails && (!vendorSetupRequired || vendorLinkConfigured)
      && txGear >= 1 && txGear <= peerMaxGear && rxGear >= 1
      && rxGear <= localMaxGear && (1...lanes).contains(attributes[0x1560] ?? 0)
      && (1...lanes).contains(attributes[0x1580] ?? 0) && attributes[0x1569] == 1
      && attributes[0x1584] == 1 && (series == 1 || series == 2)
    if possible {
      gear = min(txGear, rxGear)
      powerModeResult = 1
    } else {
      powerModeResult = 5
    }
    interruptStatus |= 1 << 4
  }

  private func bigEndian(_ base: UnsafeRawPointer, _ offset: Int, _ count: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<count {
      value = value << 8 | UInt64(base.load(fromByteOffset: offset + index, as: UInt8.self))
    }
    return value
  }

  /// Serve the request in slot 0. A request the controller cannot parse
  /// completes with an overall command status; one the device is never
  /// asked or never answers leaves the doorbell set.
  private func serve() {
    guard let entry = rig.host(listBase, 32) else { return }
    let word0 = entry.load(as: UInt32.self)
    let descriptor = entry.load(fromByteOffset: 16, as: UInt64.self)
    let word6 = entry.load(fromByteOffset: 24, as: UInt32.self)
    let word7 = entry.load(fromByteOffset: 28, as: UInt32.self)
    if word0 & (1 << 24) != 0 { interruptsRequested = true }
    let responseBytes = UInt64(word6 & 0xffff) * 4
    func finish(_ status: UInt8) {
      entry.storeBytes(of: status, toByteOffset: 8, as: UInt8.self)
      doorbell &= ~1
      completed |= 1
      interruptStatus |= 1
    }
    guard word0 >> 28 == 1, descriptor % 128 == 0, responseBytes >= 32,
      let request = rig.host(descriptor, 32),
      let response = rig.host(descriptor + UInt64(word6 >> 16) * 4, responseBytes)
    else {
      finish(0x01)
      return
    }
    response.initializeMemory(as: UInt8.self, repeating: 0, count: Int(responseBytes))
    let source = UnsafeRawPointer(request)
    let type = source.load(as: UInt8.self) & 0x3f
    // The task tag of a single-doorbell request is its slot.
    guard source.load(fromByteOffset: 3, as: UInt8.self) == 0 else {
      finish(0x01)
      return
    }
    switch type {
    case 0x00:
      response.storeBytes(of: 0x20, as: UInt8.self)
      finish(0)
    case 0x16:
      query(source, response, responseBytes)
      finish(0)
    case 0x01:
      guard
        let status = command(
          source, response, direction: (word0 >> 25) & 3,
          regions: descriptor + UInt64(word7 >> 16) * 4, regionCount: UInt64(word7 & 0xffff))
      else { return }
      finish(status)
    default: finish(0x01)
    }
  }

  private func query(
    _ request: UnsafeRawPointer, _ response: UnsafeMutableRawPointer, _ room: UInt64
  ) {
    let function = request.load(fromByteOffset: 5, as: UInt8.self)
    let opcode = request.load(fromByteOffset: 12, as: UInt8.self)
    let identifier = request.load(fromByteOffset: 13, as: UInt8.self)
    let index = request.load(fromByteOffset: 14, as: UInt8.self)
    response.storeBytes(of: 0x36, as: UInt8.self)
    response.storeBytes(of: function, toByteOffset: 5, as: UInt8.self)
    for offset in 12..<16 {
      response.storeBytes(
        of: request.load(fromByteOffset: offset, as: UInt8.self), toByteOffset: offset,
        as: UInt8.self)
    }
    var answer: UInt8 = 0
    switch (function, opcode, identifier) {
    case (0x81, 6, 1):
      initPollsLeft = initPolls
      deviceReady = initPolls == 0
      response.storeBytes(of: 1, toByteOffset: 23, as: UInt8.self)
    case (0x01, 5, 1):
      if initPollsLeft > 0 {
        initPollsLeft -= 1
        if initPollsLeft == 0 { deviceReady = true }
        response.storeBytes(of: 1, toByteOffset: 23, as: UInt8.self)
      }
    case (0x01, 1, 2):
      guard index == unit else {
        answer = 0xfc
        break
      }
      var descriptor = [UInt8](repeating: 0, count: 0x2d)
      descriptor[0] = 0x2d
      descriptor[1] = 2
      descriptor[2] = unit
      descriptor[3] = unitEnabled
      descriptor[5] = writeProtect
      descriptor[6] = 32
      descriptor[10] = UInt8(blockShift)
      let blocks = blocksBefore + UInt64(rig.disk.count) / blockBytes
      for byte in 0..<8 {
        descriptor[11 + byte] = UInt8(truncatingIfNeeded: blocks >> (8 * UInt64(7 - byte)))
      }
      let asked = Int(bigEndian(request, 18, 2))
      let length = min(asked, descriptor.count, Int(room) - 32)
      response.storeBytes(of: UInt8(length), toByteOffset: 11, as: UInt8.self)
      response.storeBytes(of: UInt8(length), toByteOffset: 19, as: UInt8.self)
      for byte in 0..<length {
        response.storeBytes(of: descriptor[byte], toByteOffset: 32 + byte, as: UInt8.self)
      }
    default: answer = 0xfe
    }
    response.storeBytes(of: answer, toByteOffset: 6, as: UInt8.self)
  }

  /// The overall command status of a SCSI command; nil when it is never
  /// answered.
  private func command(
    _ request: UnsafeRawPointer, _ response: UnsafeMutableRawPointer, direction: UInt32,
    regions: UInt64, regionCount: UInt64
  ) -> UInt8? {
    let flags = request.load(fromByteOffset: 1, as: UInt8.self)
    let lun = request.load(fromByteOffset: 2, as: UInt8.self)
    let expected = bigEndian(request, 12, 4)
    let opcode = request.load(fromByteOffset: 16, as: UInt8.self)
    response.storeBytes(of: 0x21, as: UInt8.self)
    response.storeBytes(of: lun, toByteOffset: 2, as: UInt8.self)
    /// CHECK CONDITION with fixed-format sense data, reported as devices
    /// (and QEMU's) do: a target failure.
    func check(_ key: UInt8) -> UInt8 {
      response.storeBytes(of: 1, toByteOffset: 6, as: UInt8.self)
      response.storeBytes(of: 2, toByteOffset: 7, as: UInt8.self)
      response.storeBytes(of: 20, toByteOffset: 11, as: UInt8.self)
      response.storeBytes(of: 18, toByteOffset: 33, as: UInt8.self)
      response.storeBytes(of: 0x70, toByteOffset: 34, as: UInt8.self)
      response.storeBytes(of: key, toByteOffset: 36, as: UInt8.self)
      return 0
    }
    // A device that was not told to initialise serves no unit.
    guard deviceReady, lun == unit else { return check(5) }
    if unitAttention {
      unitAttention = false
      return check(6)
    }
    if opcode == 0x00 { return 0 }
    guard opcode == 0x2a || opcode == 0x8a || opcode == 0x35 else { return check(5) }

    ioCommands += 1
    if fatalAtCommand == ioCommands {
      interruptStatus |= 1 << 16
      return nil
    }
    if silentAtCommand == ioCommands {
      rig.powerCut()
      return nil
    }
    if failAtCommand == ioCommands { return check(3) }
    if targetFailureAtCommand == ioCommands {
      response.storeBytes(of: 1, toByteOffset: 6, as: UInt8.self)
      return 0
    }
    if opcode == 0x35 {
      guard direction == 0, flags & 0x60 == 0, expected == 0 else { return 0x05 }
      flushes += 1
      rig.flush()
      return 0
    }
    let long = opcode == 0x8a
    let start = bigEndian(request, 18, long ? 8 : 4)
    let count = bigEndian(request, long ? 26 : 23, long ? 4 : 2)
    let bytes = count * blockBytes
    // The transfer the request states, the one the command block names and
    // the data regions agree.
    guard direction == 1, flags & 0x60 == 0x20, expected == bytes, count != 0 else { return 0x05 }
    guard start >= blocksBefore else { return check(5) }
    var offset = (start - blocksBefore) * blockBytes
    var total: UInt64 = 0
    for index in 0..<regionCount {
      guard let region = rig.host(regions + index * 16, 16) else { return 0x01 }
      let address = region.load(as: UInt64.self)
      let field = region.load(fromByteOffset: 12, as: UInt32.self)
      let size = UInt64(field & 0x3ffff) + 1
      guard field >> 18 == 0, size % 4 == 0, address % 4 == 0,
        wideAddresses || address + size <= 1 << 32, let data = rig.host(address, size)
      else { return 0x01 }
      guard total + size <= bytes else { return 0x05 }
      guard rig.store(UnsafeRawPointer(data), at: offset, bytes: size) else { return check(5) }
      offset += size
      total += size
    }
    guard total == bytes else { return 0x05 }
    writes += 1
    if gear == 0 { lowSpeedWrites += 1 }
    if long { longWrites += 1 }
    largestWrite = max(largestWrite, bytes)
    return 0
  }
}
