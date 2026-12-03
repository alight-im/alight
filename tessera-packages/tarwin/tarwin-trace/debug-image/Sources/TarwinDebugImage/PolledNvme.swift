// The polled dump writer for an NVMe boot device (NVM Express Base
// Specification 2.0, sections 3.1 and 3.5; NVM Command Set 1.0).
//
// The controller is reset, so whatever the storage driver process had queued
// is gone with its queues, and brought up again on queues in the debug
// image's work area: one admin pair and one I/O pair of sixteen entries, the
// I/O completion queue created without an interrupt. One command is in
// flight at a time and its completion is found by reading the completion
// queue's next entry.
//
// Work area pages: 0 admin submission, 1 admin completion, 2 I/O
// submission, 3 I/O completion, 4 the PRP list, 5 and up the transfer
// buffer.
public enum PolledNvmeLayout {
  public static let controlPages: UInt64 = 5
  /// One PRP list page names at most this many pages after the first.
  public static let maxTransferPages: UInt64 = 512
  static let queueEntries: UInt32 = 16
}

enum NvmeRegister {
  static let capabilities: UInt64 = 0x00
  static let configuration: UInt64 = 0x14
  static let status: UInt64 = 0x1c
  static let adminQueueAttributes: UInt64 = 0x24
  static let adminSubmission: UInt64 = 0x28
  static let adminCompletion: UInt64 = 0x30
  static let doorbells: UInt64 = 0x1000
}

enum NvmeOpcode {
  static let createSubmissionQueue: UInt8 = 0x01
  static let createCompletionQueue: UInt8 = 0x05
  static let identify: UInt8 = 0x06
  static let setFeatures: UInt8 = 0x09
  static let flush: UInt8 = 0x00
  static let write: UInt8 = 0x01
}

struct NvmeQueue {
  let identifier: UInt32
  let submissionPage: UInt64
  let completionPage: UInt64
  var tail: UInt32 = 0
  var head: UInt32 = 0
  var phase: UInt32 = 1
}

public struct PolledNvme<Access: PolledDeviceAccess>: PolledBlockDevice, ~Copyable {
  let access: Access
  let registers: UInt64
  let work: PolledWorkArea
  let limits: PolledLimits
  let namespace: UInt32
  let partition: DumpPartition
  var admin = NvmeQueue(identifier: 0, submissionPage: 0, completionPage: 1)
  var io = NvmeQueue(identifier: 1, submissionPage: 2, completionPage: 3)
  var doorbellStride: UInt64 = 4
  var nextCommand: UInt16 = 0
  var failed = false
  var transferBytes: UInt64 = 0

  public private(set) var blockBytes: UInt64 = 0
  /// Status field of the last completion (zero: success), for the panic log.
  public private(set) var lastStatus: UInt16 = 0

  public var blockCount: UInt64 { partition.blockCount }

  public var transfer: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      start: work.pointer(page: PolledNvmeLayout.controlPages), count: Int(transferBytes))
  }

  /// Take over the controller whose registers are at `registers` and prepare
  /// to write `partition` of `namespace`. Nil when the controller cannot be
  /// brought up within the limits, does not support 4 KiB pages or the NVM
  /// command set, the namespace's blocks carry metadata, the partition is
  /// not inside the namespace, or the work area holds no transfer block.
  public init?(
    access: Access, registers: UInt64, work: PolledWorkArea, namespace: UInt32,
    partition: DumpPartition, limits: PolledLimits = PolledLimits()
  ) {
    self.access = access
    self.registers = registers
    self.work = work
    self.limits = limits
    self.namespace = namespace
    self.partition = partition
    guard namespace != 0, namespace != UInt32.max, work.pages > PolledNvmeLayout.controlPages,
      start()
    else { return nil }
  }

  func register(_ offset: UInt64) -> UInt32 { access.load(registers + offset, width: 4) }

  func setRegister(_ offset: UInt64, _ value: UInt32) {
    access.store(registers + offset, width: 4, value)
  }

  func setRegister64(_ offset: UInt64, _ value: UInt64) {
    setRegister(offset, UInt32(truncatingIfNeeded: value))
    setRegister(offset + 4, UInt32(truncatingIfNeeded: value >> 32))
  }

  /// Wait until CSTS.RDY is `ready`. False on a fatal status, a controller
  /// that is gone, or the bound.
  func awaitReady(_ ready: Bool, microseconds: UInt64) -> Bool {
    var waited: UInt64 = 0
    while true {
      let status = register(NvmeRegister.status)
      if status == UInt32.max { return false }
      if ready, status & 2 != 0 { return false }
      if (status & 1 != 0) == ready { return true }
      if waited >= microseconds { return false }
      access.stall(microseconds: 1000)
      waited += 1000
    }
  }

  mutating func start() -> Bool {
    let capabilities =
      UInt64(register(NvmeRegister.capabilities))
      | UInt64(register(NvmeRegister.capabilities + 4)) << 32
    if capabilities == UInt64.max { return false }
    // CAP.MPSMIN: the controller must accept the 4 KiB pages the work area
    // is made of.
    if (capabilities >> 48) & 0xf != 0 { return false }
    // CAP.CSS: bit 0 the NVM command set, bit 6 one or more I/O command
    // sets (CC.CSS 110b), of which NVM is one.
    let commandSets = (capabilities >> 37) & 0xff
    let commandSet: UInt32
    if commandSets & 0x40 != 0 {
      commandSet = 6
    } else if commandSets & 1 != 0 {
      commandSet = 0
    } else {
      return false
    }
    doorbellStride = 4 << ((capabilities >> 32) & 0xf)
    let stated = ((capabilities >> 24) & 0xff) * 500_000
    let wait = stated == 0 ? limits.resetMicroseconds : stated

    let configuration = register(NvmeRegister.configuration)
    if configuration & 1 != 0 { setRegister(NvmeRegister.configuration, configuration & ~1) }
    guard awaitReady(false, microseconds: wait) else { return false }

    work.zero(page: 0, count: PolledNvmeLayout.controlPages)
    let entries = PolledNvmeLayout.queueEntries
    setRegister(NvmeRegister.adminQueueAttributes, (entries - 1) << 16 | (entries - 1))
    setRegister64(NvmeRegister.adminSubmission, work.busAddress(page: admin.submissionPage))
    setRegister64(NvmeRegister.adminCompletion, work.busAddress(page: admin.completionPage))
    // I/O completion entries of 16 bytes, submission entries of 64, 4 KiB
    // pages, round-robin arbitration, enabled.
    setRegister(NvmeRegister.configuration, 4 << 20 | 6 << 16 | commandSet << 4 | 1)
    guard awaitReady(true, microseconds: wait) else { return false }

    let pageBytes = PolledWorkArea.pageBytes
    let dataBus = work.busAddress(page: PolledNvmeLayout.controlPages)
    let data = UnsafeRawPointer(work.pointer(page: PolledNvmeLayout.controlPages))

    // Identify Controller: the largest transfer (MDTS, in minimum pages).
    guard command(admin: true, NvmeOpcode.identify, 0, dataBus, 0, 1, 0, 0) else { return false }
    let transferShift = data.load(fromByteOffset: 77, as: UInt8.self)
    var pages = min(work.pages - PolledNvmeLayout.controlPages, PolledNvmeLayout.maxTransferPages)
    if transferShift != 0, transferShift < 10 { pages = min(pages, 1 << UInt64(transferShift)) }

    // Identify Namespace: its size and the format of its blocks.
    guard command(admin: true, NvmeOpcode.identify, namespace, dataBus, 0, 0, 0, 0)
    else { return false }
    let namespaceBlocks = loadWord64(data, 0)
    let formats = UInt64(data.load(fromByteOffset: 25, as: UInt8.self))
    let selected = UInt64(data.load(fromByteOffset: 26, as: UInt8.self))
    let format = formats > 15 ? (selected & 0xf) | ((selected >> 5) & 3) << 4 : selected & 0xf
    if format > 63 { return false }
    let description = loadWord32(data, 128 + 4 * format)
    // A format with metadata needs a second buffer or interleaved blocks;
    // the dump partition's namespace is formatted without.
    if description & 0xffff != 0 { return false }
    let shift = UInt64((description >> 16) & 0xff)
    if shift < 9 || shift > 16 { return false }
    blockBytes = 1 << shift
    guard partition.fits(deviceBlocks: namespaceBlocks) else { return false }
    transferBytes = pages * pageBytes / blockBytes * blockBytes
    if transferBytes == 0 { return false }

    // The list every multi-page write names: the transfer buffer's pages
    // after the first.
    let list = work.pointer(page: 4)
    var page: UInt64 = 1
    while page < pages {
      storeWord64(list, (page - 1) * 8, dataBus + page * pageBytes)
      page += 1
    }

    // One I/O submission and one completion queue (feature 7, zero-based).
    guard command(admin: true, NvmeOpcode.setFeatures, 0, 0, 0, 7, 0, 0) else { return false }
    let size = (entries - 1) << 16 | io.identifier
    // Physically contiguous, interrupts disabled.
    guard
      command(
        admin: true, NvmeOpcode.createCompletionQueue, 0,
        work.busAddress(page: io.completionPage), 0, size, 1, 0),
      command(
        admin: true, NvmeOpcode.createSubmissionQueue, 0,
        work.busAddress(page: io.submissionPage), 0, size, io.identifier << 16 | 1, 0)
    else { return false }
    return true
  }

  /// Run one command to completion. False when the controller refused it,
  /// reported a fatal status, answered for another command or did not
  /// answer within the bound; after the last three the controller is not
  /// used again.
  mutating func command(
    admin useAdmin: Bool, _ opcode: UInt8, _ namespace: UInt32, _ first: UInt64,
    _ second: UInt64, _ word10: UInt32, _ word11: UInt32, _ word12: UInt32
  ) -> Bool {
    if failed { return false }
    var queue = useAdmin ? admin : io
    let entries = PolledNvmeLayout.queueEntries
    let identifier = nextCommand
    nextCommand &+= 1

    let entry = work.pointer(page: queue.submissionPage) + Int(queue.tail * 64)
    entry.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    storeWord32(entry, 0, UInt32(opcode) | UInt32(identifier) << 16)
    storeWord32(entry, 4, namespace)
    storeWord64(entry, 24, first)
    storeWord64(entry, 32, second)
    storeWord32(entry, 40, word10)
    storeWord32(entry, 44, word11)
    storeWord32(entry, 48, word12)
    queue.tail = (queue.tail + 1) % entries
    let doorbell = registers + NvmeRegister.doorbells + UInt64(2 * queue.identifier) * doorbellStride
    access.store(doorbell, width: 4, queue.tail)

    let completions = work.pointer(page: queue.completionPage)
    var spins: UInt64 = 0
    var waited: UInt64 = 0
    var word: UInt32 = 0
    while true {
      word = deviceWord32(completions, UInt64(queue.head) * 16 + 12)
      if (word >> 16) & 1 == queue.phase { break }
      if spins < limits.spins {
        spins += 1
        continue
      }
      let status = register(NvmeRegister.status)
      if status == UInt32.max || status & 2 != 0 || waited >= limits.commandMicroseconds {
        failed = true
        return false
      }
      access.stall(microseconds: limits.pollMicroseconds)
      waited += limits.pollMicroseconds
    }
    queue.head += 1
    if queue.head == entries {
      queue.head = 0
      queue.phase ^= 1
    }
    access.store(doorbell + doorbellStride, width: 4, queue.head)
    if useAdmin { admin = queue } else { io = queue }
    if UInt16(truncatingIfNeeded: word) != identifier {
      failed = true
      return false
    }
    lastStatus = UInt16(truncatingIfNeeded: word >> 17)
    return lastStatus == 0
  }

  public mutating func write(block: UInt64, blocks: UInt64) -> Bool {
    guard blocks != 0, blocks <= transferBytes / blockBytes, block <= partition.blockCount,
      blocks <= partition.blockCount - block
    else { return false }
    let pageBytes = PolledWorkArea.pageBytes
    let pages = (blocks * blockBytes + pageBytes - 1) / pageBytes
    let dataBus = work.busAddress(page: PolledNvmeLayout.controlPages)
    let second: UInt64 =
      pages == 1 ? 0 : pages == 2 ? dataBus + pageBytes : work.busAddress(page: 4)
    let start = partition.firstBlock + block
    return command(
      admin: false, NvmeOpcode.write, namespace, dataBus, second,
      UInt32(truncatingIfNeeded: start), UInt32(truncatingIfNeeded: start >> 32),
      UInt32(blocks - 1))
  }

  public mutating func flush() -> Bool {
    command(admin: false, NvmeOpcode.flush, namespace, 0, 0, 0, 0, 0)
  }
}
