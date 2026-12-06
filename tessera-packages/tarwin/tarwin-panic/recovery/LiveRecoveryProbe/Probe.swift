import TRFS
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate
import TarwinUpdateDigest

// Tarwin §30.3, run where recovery runs: `RecoveryProgram` as freestanding
// Embedded Swift on an emulated machine, serving the real `tarwin-recover`
// over the machine's UART through `SerialRecoveryLink` (decision PN-057).
//
// What is real: the program, the serial link and its UART driver, the TRFS
// slot images it scrubs, repairs and restores, the train authentication of
// tarwin-update, the panic record it finds through the boot information and
// a memory map, the wire to the host.
//
// What is a model, because no Tarwin device has these yet: the slots are
// ranges of the machine's RAM the harness loaded, not a storage device; the
// key chain is the bench's (a signature is the SHA-256 of what it signs, a
// boot set's archive is its claims), not the device's root of trust; the
// secure element is a credential compared in memory with an attempt
// counter; the boot-set and slot-state stores are a block of RAM.
//
// Two compositions share this file. `Bare.swift` starts it bare, with the
// boot information the harness wrote into the device block: no boot loader
// loaded that one. `../RecoveryBootSet` is the kernel of a signed recovery
// boot set `tarboot` starts, with the boot information `tarboot` hands it
// (decision PN-059).

// Where the harness put things, from `machineRAMBase`. The device block
// says how large the slots are and where the memory map is.
enum Layout {
  static var slotA: UInt { 0x0800_0000 }
  static var slotB: UInt { 0x1000_0000 }
  static var slotBytes: UInt { 0x0800_0000 }
  static var device: UInt { 0x1800_0000 }
  static var staging: UInt { 0x1c00_0000 }
  static var stagingBytes: Int { 0x0400_0000 }
  static var work: UInt { 0x2000_0000 }
  static var workWords: Int { 1 << 16 }
  static var frameBytes: Int { (1 << 16) + 4096 }
  static var logBytes: Int { 4096 }
}

// The device block.
enum Device {
  static var magic: UInt64 { 0x3156_4544_5643_5254 }  // "TRCVDEV1"
  static var blocksPerSlot: Int { 8 }
  static var slotState: Int { 16 }
  static var credentialBytes: Int { 24 }
  static var credential: Int { 32 }
  static var credentialCapacity: Int { 64 }
  static var attemptsLeft: Int { 96 }
  static var mapAddress: Int { 104 }
  static var mapCount: Int { 112 }
  static var panicRecord: Int { 120 }
  static var userData: Int { 128 }
  static var userDataBytes: Int { 136 }
  static var keys: Int { 144 }
  static var keyBytes: Int { 32 }
  /// The boot composition's preserved watchdog-reset indication: 0 no,
  /// 1 yes, anything else unknown. In this probe the harness seeds it as
  /// boot evidence; it is not watchdog hardware state.
  static var watchdogResetIndication: Int { 176 }
  static var bootSets: Int { 0x1000 }
  static var bootSetStride: Int { 0x4000 }
  static var bytes: Int { 0x10_0000 }
}

func ram(_ offset: UInt, _ count: Int) -> UnsafeMutableRawBufferPointer {
  UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: machineRAMBase + offset), count: count)
}

var deviceBlock: UnsafeMutableRawBufferPointer { ram(Layout.device, Device.bytes) }

func word(_ bytes: UnsafeMutableRawBufferPointer, _ at: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { value |= UInt64(bytes[at + index]) << (UInt64(index) * 8) }
  return value
}

func setWord(_ bytes: UnsafeMutableRawBufferPointer, _ at: Int, _ value: UInt64) {
  for index in 0..<8 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (UInt64(index) * 8)) }
}

/// A slot's system volume: a range of RAM.
struct MemoryMedia: TrfsMedia, SectorMedia {
  let base: UInt
  let blocks: UInt64

  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, into.count == 4096 else { return false }
    into.copyMemory(from: UnsafeRawBufferPointer(ram(base + UInt(block) * 4096, 4096)))
    return true
  }

  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, from.count == 4096 else { return false }
    ram(base + UInt(block) * 4096, 4096).copyMemory(from: from)
    return true
  }

  func flush() -> Bool { true }
}

/// The model key chain (see the head of this file).
struct ModelAuthority: TrainAuthority {
  func manifestAuthentic(_ manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer)
    -> Bool
  {
    signature.count == 32 && Digest256(signature, at: 0) == SHA256.hash(manifest)
  }

  func authenticateBootSet(_ bootSet: BootSetObjects) -> BootSetClaims? {
    let archive = bootSet.archive
    guard archive.count >= 41, bootSet.signature.count == 32,
      Digest256(bootSet.signature, at: 0) == SHA256.hash(archive),
      let slot = TarwinBoot.BootSlot(rawValue: archive[40])
    else { return nil }
    var version: UInt64 = 0
    for index in 0..<8 { version |= UInt64(archive[index]) << (UInt64(index) * 8) }
    return BootSetClaims(
      securityVersion: version, systemRoot: Digest256(archive, at: 8), slot: slot)
  }

  func securityFloor() -> UInt64 { 1 }
}

/// A machine whose boot needs no driver beyond the kernel's.
struct NoDrivers: RequiredDriverInventory {
  var requiredDriverCount: Int { 0 }
  func requiredDriver(at index: Int) -> RequiredDriver {
    RequiredDriver(identifier: 0, api: DriverAPIVersion(year: 1, month: 1)!)
  }
}

struct BlockBootSets: BootSetStore {
  private func area(_ slot: TarwinBoot.BootSlot) -> UnsafeMutableRawBufferPointer {
    let from = Device.bootSets + Int(slot.rawValue) * Device.bootSetStride
    return UnsafeMutableRawBufferPointer(rebasing: deviceBlock[from..<(from + Device.bootSetStride)])
  }

  mutating func write(_ bootSet: BootSetObjects, slot: TarwinBoot.BootSlot) -> Bool {
    let area = area(slot)
    guard bootSet.archive.count + bootSet.signature.count <= area.count - 16 else { return false }
    // The lengths go last: a write cut short leaves no boot set, not half of one.
    setWord(area, 0, 0)
    UnsafeMutableRawBufferPointer(rebasing: area[16...]).copyMemory(from: bootSet.archive)
    UnsafeMutableRawBufferPointer(rebasing: area[(16 + bootSet.archive.count)...])
      .copyMemory(from: bootSet.signature)
    setWord(area, 8, UInt64(bootSet.signature.count))
    setWord(area, 0, UInt64(bootSet.archive.count))
    return true
  }

  mutating func read(slot: TarwinBoot.BootSlot, _ body: (BootSetObjects) -> Bool) -> Bool {
    let area = area(slot)
    let archive = word(area, 0)
    let signature = word(area, 8)
    guard archive > 0, archive <= UInt64(area.count - 16),
      signature <= UInt64(area.count - 16) - archive
    else { return false }
    let split = 16 + Int(archive)
    return body(
      BootSetObjects(
        archive: UnsafeRawBufferPointer(rebasing: area[16..<split]),
        signature: UnsafeRawBufferPointer(rebasing: area[split..<(split + Int(signature))])))
  }
}

struct BlockSlots: ProtectedSlotStore {
  mutating func read() -> ProtectedSlotConfiguration? {
    let block = deviceBlock
    let at = Device.slotState
    return ProtectedSlotConfiguration(
      active: block[at], a: SlotState(tries: block[at + 1], confirmed: block[at + 2] != 0),
      b: SlotState(tries: block[at + 3], confirmed: block[at + 4] != 0),
      recoveryRequested: block[at + 5] != 0)
  }

  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    let block = deviceBlock
    let at = Device.slotState
    block[at] = configuration.active
    block[at + 1] = configuration.a.tries
    block[at + 2] = configuration.a.confirmed ? 1 : 0
    block[at + 3] = configuration.b.tries
    block[at + 4] = configuration.b.confirmed ? 1 : 0
    block[at + 5] = configuration.recoveryRequested ? 1 : 0
    return true
  }
}

/// The model secure element and the user-data volume.
struct ModelElement: EraseDevice {
  mutating func checkCredential(_ credential: UnsafeRawBufferPointer) -> CredentialVerdict {
    let block = deviceBlock
    let enrolled = Int(truncatingIfNeeded: word(block, Device.credentialBytes))
    guard enrolled > 0, enrolled <= Device.credentialCapacity else { return .notEnrolled }
    let left = word(block, Device.attemptsLeft)
    guard left > 0 else { return .lockedOut }
    // Every byte is compared whatever the ones before it were.
    var difference = UInt8(credential.count == enrolled ? 0 : 1)
    for index in 0..<enrolled {
      let given = index < credential.count ? credential[index] : 0
      difference |= given ^ block[Device.credential + index]
    }
    guard difference == 0 else {
      setWord(block, Device.attemptsLeft, left - 1)
      return .rejected
    }
    return .confirmed
  }

  mutating func destroyKeys() -> Bool {
    let block = deviceBlock
    for index in 0..<Device.keyBytes { block[Device.keys + index] = 0 }
    return true
  }

  mutating func removeCredential() -> Bool {
    let block = deviceBlock
    for index in 0..<Device.credentialCapacity { block[Device.credential + index] = 0 }
    setWord(block, Device.credentialBytes, 0)
    return true
  }

  mutating func discardUserData() -> Bool {
    let block = deviceBlock
    let from = word(block, Device.userData)
    let count = word(block, Device.userDataBytes)
    guard from <= UInt64(Device.bytes), count <= UInt64(Device.bytes) - from else { return false }
    for index in Int(from)..<Int(from + count) { block[index] = 0 }
    return true
  }
}

/// Physical memory as the composition reaches it: the machine's RAM only.
struct RAMMemory: DiagnosticMemory {
  mutating func read(physical address: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    let base = UInt64(machineMemoryBase)
    let extent = UInt64(machineMemoryBytes)
    guard address >= base, address - base <= extent, UInt64(bytes.count) <= extent - (address - base)
    else { return false }
    bytes.copyMemory(
      from: UnsafeRawBufferPointer(
        start: UnsafeRawPointer(bitPattern: UInt(address)), count: bytes.count))
    return true
  }
}

/// The probe's own log: what it did since it started, one line each.
struct ProbeLog: DiagnosticBytes {
  static var memory: UnsafeMutableRawBufferPointer {
    ram(Layout.work + UInt(3 * 4096), Layout.logBytes)
  }

  static func note(_ text: StaticString) {
    machineNote(text)
    let memory = memory
    var used = Int(truncatingIfNeeded: word(memory, 0))
    text.withUTF8Buffer {
      guard used + $0.count + 1 <= memory.count - 8 else { return }
      for byte in $0 {
        memory[8 + used] = byte
        used += 1
      }
      memory[8 + used] = 0x0a
      used += 1
    }
    setWord(memory, 0, UInt64(used))
  }

  mutating func byteCount() -> UInt64? {
    let used = word(Self.memory, 0)
    return used == 0 ? nil : used
  }

  mutating func read(at offset: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    let used = word(Self.memory, 0)
    guard offset <= used, UInt64(into.count) <= used - offset else { return false }
    let from = 8 + Int(offset)
    into.copyMemory(from: UnsafeRawBufferPointer(rebasing: Self.memory[from..<(from + into.count)]))
    return true
  }
}

struct ProbeMachine: RecoveryMachine {
  var authority = ModelAuthority()
  var drivers = NoDrivers()
  var images: TrfsSlotImages<MemoryMedia>
  var snapshots: TrfsSlotVolumes<MemoryMedia>
  var bootSets = BlockBootSets()
  var slots = BlockSlots()
  var element = ModelElement()
  var diagnostics: BootDiagnosticSource<RAMMemory, ProbeLog, NoDiagnosticBytes>
  var carried = NoCarriedTrains()

  var watchdogResetIndication: Bool? {
    switch deviceBlock[Device.watchdogResetIndication] {
    case 0: return false
    case 1: return true
    default: return nil
    }
  }
}

/// Compose the recovery program over the device the harness laid out and
/// serve the host until the link is lost. `info` is the boot information the
/// diagnostics are found through; `bootSlot` is the slot it was booted from.
/// Returns only on a failure, with its number.
func serveRecovery(info: BootInfo, bootSlot: TarwinPanic.BootSlot) -> UInt32 {
  let block = deviceBlock
  guard word(block, 0) == Device.magic else { return 10 }
  let blocks = word(block, Device.blocksPerSlot)
  guard blocks > 0, blocks <= UInt64(Layout.slotBytes / 4096) else { return 11 }
  guard let port = machinePort() else { return 12 }

  let page = 4096
  setWord(ProbeLog.memory, 0, 0)
  let work = UnsafeMutableBufferPointer<UInt64>(
    start: ram(Layout.work + UInt(4 * page), Layout.workWords * 8).baseAddress!
      .bindMemory(to: UInt64.self, capacity: Layout.workWords),
    count: Layout.workWords)
  let a = MemoryMedia(base: Layout.slotA, blocks: blocks)
  let b = MemoryMedia(base: Layout.slotB, blocks: blocks)
  guard
    let images = TrfsSlotImages(
      a: a, b: b, scratch: ram(Layout.work, page), page: ram(Layout.work + UInt(page), page),
      work: work),
    let snapshots = TrfsSlotVolumes(a: a, b: b, scratch: ram(Layout.work + UInt(2 * page), page))
  else { return 13 }

  let machine = ProbeMachine(
    images: images, snapshots: snapshots,
    diagnostics: BootDiagnosticSource(
      info: info, memory: RAMMemory(), recoveryLog: ProbeLog(), kernelDump: NoDiagnosticBytes()))
  let frame = ram(Layout.work + UInt(4 * page + Layout.workWords * 8), Layout.frameBytes)
  guard
    var program = RecoveryProgram(
      bootSlot: bootSlot, image: .release, machine: machine,
      link: SerialRecoveryLink(port: port, wait: SerialWaitForever()),
      staging: ram(Layout.staging, Layout.stagingBytes), frame: frame)
  else { return 14 }

  ProbeLog.note("recovery: serving the host over the serial line")
  while true {
    switch program.serve() {
    case .answered(let kind):
      switch kind {
      case .recover: ProbeLog.note("recovery: slots recovered as answered")
      case .erase, .continueErase: ProbeLog.note("recovery: erase answered")
      case .export: ProbeLog.note("recovery: diagnostics exported")
      default: break
      }
    case .rejected:
      ProbeLog.note("recovery: a frame was rejected")
    case .restart:
      // The host has its answer once the line is empty.
      guard program.link.drain() else { return 15 }
      machineReset()
    case .linkLost:
      return 16
    }
  }
}
