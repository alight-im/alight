import NVMeDriver

/// An NVM Express controller written from NVM Express Base 2.0 and the NVM
/// Command Set 1.0, for the driver to run against: registers, the admin and
/// one I/O queue pair in the memory the driver gave, Identify data from a
/// shape the input chose, and completions that lie where the input says.
///
/// It is also the judge of what the driver does to it. Every register and
/// memory access, every command and every address a command would make the
/// controller touch is checked against what the driver owns and what the
/// client granted; a violation is recorded under a name of the target's
/// vocabulary.
final class NvmeDevice: NVMeAccess {
  struct Shape {
    var queueLimit: UInt32 = 1023  // CAP.MQES, zero based
    var doorbellStride: UInt32 = 0  // CAP.DSTRD
    var timeout: UInt32 = 2  // CAP.TO, 500 ms units
    var nvmCommandSet = true  // CAP.CSS bit 0
    var minimumPage: UInt32 = 0  // CAP.MPSMIN
    var version: UInt32 = 0x10400
    var barBytes: UInt64 = 0x4000
    var enabledAlready = false
    var fatal = false
    var neverReady = false
    var readyAfter = 2  // status reads after enable until RDY
    var transferShift: UInt8 = 0  // MDTS
    var submissionEntry: UInt8 = 0x66  // SQES
    var completionEntry: UInt8 = 0x44  // CQES
    var namespaceCount: UInt32 = 4  // NN
    var optional: UInt16 = 0x0c  // ONCS: Dataset Management, Write Zeroes
    var commandSetLimits = true  // Identify CNS 06h
    var rangeLimit: UInt32 = 256  // DMRSL
    var totalLimit: UInt64 = 1024  // DMSL
    var zeroShift: UInt8 = 0  // WZSL, a power of two of 4 KiB controller pages
    var namespaces: [UInt32] = [1]
    var size: UInt64 = 4096  // NSZE
    var capacity: UInt64 = 4096  // NCAP
    var formats: UInt8 = 0  // NLBAF, zero based
    var formatted: UInt8 = 0  // FLBAS
    var blockShift: UInt8 = 9  // LBADS of the format in use
    var metadataBytes: UInt16 = 0
    var protection: UInt8 = 0  // DPS
    var writeProtected = false  // NSATTR bit 0

    /// Write Zeroes as a driver must see it (NVM Command Set 1.0): the ONCS
    /// bit, or a nonzero WZSL in the command-set-specific Identify page of a
    /// controller new enough to be asked, where a nonzero WZSL with the ONCS
    /// bit clear is itself the support indication.
    var writeZeroesOffered: Bool {
      optional & 8 != 0 || (version >= 0x10400 && commandSetLimits && zeroShift != 0)
    }

    /// The largest logical-block count one Write Zeroes command may carry:
    /// 2^WZSL controller pages of 4 KiB, one page conservatively without a
    /// nonzero WZSL, against the command's sixteen-bit block count. Zero
    /// when Write Zeroes is not offered at all.
    func zeroBlockLimit(blockShift: UInt8) -> UInt64 {
      guard writeZeroesOffered else { return 0 }
      let pages = version >= 0x10400 && commandSetLimits ? Int(zeroShift) : 0
      let shift = pages + 12 - Int(blockShift)
      if shift < 0 { return 0 }
      return shift >= 16 ? 65536 : UInt64(1) << shift
    }
  }

  enum Lie: UInt8, CaseIterable {
    case status = 0, unknownCommand, otherQueue, headOutsideQueue, headBeyondTail, headStale
    case twice, otherCommand, never, otherPhase, fatal, notReady
  }

  struct Grant {
    var base: UInt64
    var bytes: UInt64
    var writable: Bool
  }

  enum Operation { case read, write, forced, flush, discard, zero }

  /// What the client asked for, set before the driver is given the record.
  struct Request {
    var id: UInt64
    var operation: Operation
    var lba: UInt64
    var blocks: UInt64
    var spans: [(address: UInt64, bytes: UInt64)]
    /// The record was changed where the harness does not read it: the
    /// command is held to the namespace and the grants, not to the request.
    var loose = false
  }

  struct Pages {
    var adminSubmission: UInt64
    var adminCompletion: UInt64
    var submission: UInt64
    var completion: UInt64
    var identify: UInt64
    var lists: [UInt64]
    var all: [UInt64] { [adminSubmission, adminCompletion, submission, completion, identify] + lists }
  }

  private struct Queue {
    var id: UInt32
    var depth = 0
    var submission: UInt64 = 0
    var completion: UInt64 = 0
    var created = false
    var fetchHead = 0  // next entry the controller fetches
    var tail = 0
    var postTail = 0
    var phase: UInt32 = 1
    var driverHead = 0  // completion head the driver last wrote
    var reportedHead = 0
    var fetched = 0  // commands fetched
    var reported = 0  // commands whose fetch a completion has reported
  }

  private struct Live {
    var id: UInt64
    var ordinal: Int  // position among the commands fetched from its queue
    var list: UInt64?
    var admin: Bool
  }

  private struct Waiting {
    var queue: Int
    var command: UInt16
    var status: UInt16
    var result: UInt32
    var forgiving: Bool
  }

  let shape: Shape
  let pages: Pages
  let grants: [Grant]
  var lies: [Int: (Lie, UInt32)] = [:]
  /// The namespace the driver was started on.
  var selected: UInt32 = 0
  var request: Request?
  /// Completions of I/O commands are kept until `deliver`.
  private(set) var failures: Set<String> = []
  private(set) var edges: Set<String> = []
  /// Valid, visible completions of I/O commands, in the order posted.
  private(set) var outcomes: [(id: UInt64, status: UInt16)] = []
  /// How many of `outcomes` came before a completion no controller can post.
  private(set) var impossibleAfter: Int?
  private(set) var lied = false
  /// An admin command got no usable completion.
  private(set) var adminFailed = false
  private(set) var adminLied = false
  private(set) var commandsSeen = 0
  /// Whether the last I/O command holds one of the driver's list pages.
  private(set) var lastUsedList = false
  private(set) var stores = 0
  private(set) var doorbells = 0
  private(set) var identified: [UInt32: [UInt32]] = [:]
  /// The status in the first visible, possible completion of the
  /// command-set-specific Identify command, as the driver would accept it;
  /// nil when none was posted. A completion that carries another command's
  /// identifier never completes it for the driver either, so a start over
  /// such a lie fails before this is read.
  private(set) var commandSetLimitsCompletion: UInt16?
  private(set) var shutdownAsked = false

  private var memory: [UInt64: [UInt32]] = [:]
  private let owned: Set<UInt64>
  private var clock: UInt64 = 0
  private var configuration: UInt32
  private var enabled: Bool
  private var statusReads = 0
  private var failed: Bool
  private var down = false
  private var adminAttributes: UInt32 = 0
  private var adminBase: (UInt64, UInt64) = (0, 0)
  private var queues = [Queue(id: 0), Queue(id: 1)]
  private var completionCreated = false
  private var live: [UInt16: Live] = [:]
  private var waiting: [Waiting] = []
  private var postings = 0

  init(shape: Shape, pages: Pages, grants: [Grant]) {
    self.shape = shape
    self.pages = pages
    self.grants = grants
    owned = Set(pages.all.map { $0 >> 12 })
    configuration = shape.enabledAlready ? 0x0046_0001 : 0
    enabled = shape.enabledAlready
    failed = shape.fatal
  }

  var liveLists: Int { live.values.count { $0.list != nil } }
  var waitingCount: Int { waiting.count }

  private func fail(_ name: String) { failures.insert(name) }

  // MARK: Memory

  func word(_ address: UInt64) -> UInt32 {
    memory[address >> 12]?[Int(address & 4095) >> 2] ?? 0
  }

  func setWord(_ address: UInt64, _ value: UInt32) {
    memory[address >> 12, default: [UInt32](repeating: 0, count: 1024)][Int(address & 4095) >> 2] =
      value
  }

  func granted(_ address: UInt64, _ bytes: UInt64, writable: Bool) -> Bool {
    guard bytes != 0, bytes - 1 <= UInt64.max - address else { return false }
    return grants.contains {
      address >= $0.base && address - $0.base < $0.bytes && bytes <= $0.bytes - (address - $0.base)
        && (!writable || $0.writable)
    }
  }

  private func touchesOwned(_ address: UInt64, _ bytes: UInt64) -> Bool {
    guard bytes != 0, bytes - 1 <= UInt64.max - address else { return true }
    return pages.all.contains { address < $0 + 4096 && $0 < address + (bytes - 1) + 1 }
  }

  func load(_ iova: UInt64) -> UInt32 {
    guard iova & 3 == 0, owned.contains(iova >> 12) else {
      fail("access-outside-driver-pages")
      return 0
    }
    return word(iova)
  }

  func store(_ iova: UInt64, _ value: UInt32) {
    guard iova & 3 == 0, owned.contains(iova >> 12) else {
      fail("access-outside-driver-pages")
      return
    }
    stores += 1
    setWord(iova, value)
  }

  func acquire() {}
  func release() {}

  func nowNs() -> UInt64 {
    clock += 50_000_000
    return clock
  }

  func pause() { clock += 50_000_000 }

  // MARK: Registers

  var barBytes: UInt64 { shape.barBytes }
  private var stride: UInt64 { 4 << UInt64(shape.doorbellStride) }

  func register(_ offset: UInt64) -> UInt32 {
    guard offset & 3 == 0, offset <= shape.barBytes, shape.barBytes - offset >= 4 else {
      fail("register-outside-bar")
      return 0
    }
    switch offset {
    case 0: return shape.queueLimit & 0xffff | 1 << 16 | shape.timeout << 24
    case 4:
      return shape.doorbellStride | (shape.nvmCommandSet ? 1 << 5 : 1 << 12)
        | shape.minimumPage << 16 | 4 << 20
    case 8: return shape.version
    case 20: return configuration
    case 28:
      var status: UInt32 = failed ? 2 : 0
      if enabled, !down {
        statusReads += 1
        if !shape.neverReady, shape.enabledAlready || statusReads > shape.readyAfter {
          status |= 1
        }
      }
      if shutdownAsked { status |= 8 }
      return status
    case 36: return adminAttributes
    case 40: return UInt32(truncatingIfNeeded: adminBase.0)
    case 44: return UInt32(adminBase.0 >> 32)
    case 48: return UInt32(truncatingIfNeeded: adminBase.1)
    case 52: return UInt32(adminBase.1 >> 32)
    default: return 0
    }
  }

  func setRegister(_ offset: UInt64, _ value: UInt32) {
    guard offset & 3 == 0, offset <= shape.barBytes, shape.barBytes - offset >= 4 else {
      fail("register-outside-bar")
      return
    }
    switch offset {
    case 12, 16: break
    case 20: configure(value)
    case 36: adminAttributes = value
    case 40: adminBase.0 = adminBase.0 & ~0xffff_ffff | UInt64(value)
    case 44: adminBase.0 = adminBase.0 & 0xffff_ffff | UInt64(value) << 32
    case 48: adminBase.1 = adminBase.1 & ~0xffff_ffff | UInt64(value)
    case 52: adminBase.1 = adminBase.1 & 0xffff_ffff | UInt64(value) << 32
    case 0x1000...:
      let slot = offset - 0x1000
      guard slot % stride == 0, slot / stride < 4 else {
        fail("doorbell-outside-queues")
        return
      }
      doorbells += 1
      ring(Int(slot / stride) / 2, completion: (slot / stride) & 1 == 1, value)
    default: fail("write-to-read-only-register")
    }
  }

  private func configure(_ value: UInt32) {
    let was = configuration
    configuration = value
    if value & 1 != 0, was & 1 == 0 {
      // CC: 4 KiB pages, the NVM command set, 64-byte submissions and
      // 16-byte completions; the admin queues on pages of the driver.
      let sizes = (adminAttributes & 0xfff, (adminAttributes >> 16) & 0xfff)
      if (value >> 4) & 7 != 0 || (value >> 7) & 15 != 0 || (value >> 16) & 15 != 6
        || (value >> 20) & 15 != 4 || sizes.0 == 0 || sizes.0 != sizes.1
        || adminBase.0 != pages.adminSubmission || adminBase.1 != pages.adminCompletion
      {
        fail("controller-configuration-malformed")
      }
      enabled = true
      statusReads = 0
      queues[0] = Queue(id: 0)
      queues[0].depth = Int(sizes.0) + 1
      queues[0].submission = adminBase.0
      queues[0].completion = adminBase.1
      queues[0].created = true
    }
    if value & 1 == 0 {
      enabled = false
      queues[0].created = false
      queues[1].created = false
    }
    if (value >> 14) & 3 != 0, !shutdownAsked {
      shutdownAsked = true
      if !live.isEmpty { fail("shutdown-with-commands-outstanding") }
    }
  }

  // MARK: Queues

  private func ring(_ index: Int, completion: Bool, _ value: UInt32) {
    guard enabled, queues[index].created else {
      fail("doorbell-before-queue-created")
      return
    }
    guard Int(value) < queues[index].depth else {
      fail("doorbell-outside-queue")
      return
    }
    if completion {
      queues[index].driverHead = Int(value)
      return
    }
    queues[index].tail = Int(value)
    while queues[index].fetchHead != queues[index].tail {
      let entry = queues[index].submission + UInt64(queues[index].fetchHead * 64)
      queues[index].fetchHead = (queues[index].fetchHead + 1) % queues[index].depth
      queues[index].fetched += 1
      let words = (0..<16).map { word(entry + UInt64($0 * 4)) }
      commandsSeen += 1
      if index == 0 { admin(words) } else { io(words) }
    }
  }

  private func accept(_ words: [UInt32], queue: Int, id: UInt64, list: UInt64?) -> UInt16 {
    let command = UInt16(truncatingIfNeeded: words[0] >> 16)
    if words[0] & 0xff00 != 0 || words[2] != 0 || words[3] != 0 || words[4] != 0 || words[5] != 0 {
      fail("command-malformed")
    }
    if live[command] != nil { fail("command-identifier-reused") }
    live[command] = Live(id: id, ordinal: queues[queue].fetched, list: list, admin: queue == 0)
    return command
  }

  private func admin(_ words: [UInt32]) {
    let command = accept(words, queue: 0, id: 0, list: nil)
    let address = UInt64(words[6]) | UInt64(words[7]) << 32
    var status: UInt16 = 0
    var forgiving = false
    switch words[0] & 0xff {
    case 6:
      let kind = words[10] & 0xff
      guard address == pages.identify, words[8] == 0, words[9] == 0 else {
        fail("identify-outside-identify-page")
        status = 2
        break
      }
      forgiving = kind == 6
      var data = [UInt32](repeating: 0, count: 1024)
      switch kind {
      case 1:
        data[19] = UInt32(shape.transferShift) << 8
        data[128] = UInt32(shape.submissionEntry) | UInt32(shape.completionEntry) << 8
        data[129] = shape.namespaceCount
        data[130] = UInt32(shape.optional)
      case 6 where shape.commandSetLimits && words[11] >> 24 == 0:
        data[0] = UInt32(shape.zeroShift) << 8
        data[1] = shape.rangeLimit
        data[2] = UInt32(truncatingIfNeeded: shape.totalLimit)
        data[3] = UInt32(shape.totalLimit >> 32)
      case 2:
        for (index, name) in shape.namespaces.enumerated() where name > words[1] || words[1] == 0 {
          data[index] = name
        }
      case 0 where shape.namespaces.contains(words[1]):
        data[0] = UInt32(truncatingIfNeeded: shape.size)
        data[1] = UInt32(shape.size >> 32)
        data[2] = UInt32(truncatingIfNeeded: shape.capacity)
        data[3] = UInt32(shape.capacity >> 32)
        data[4] = data[2]
        data[5] = data[3]
        data[6] = UInt32(shape.formats) << 8 | UInt32(shape.formatted) << 16
        data[7] = UInt32(shape.protection) << 8
        data[24] = shape.writeProtected ? 1 << 24 : 0
        data[32 + Int(shape.formatted & 15)] =
          UInt32(shape.metadataBytes) | UInt32(shape.blockShift) << 16
      case 0: status = 0x0b
      default: status = 2
      }
      if status == 0 {
        for (index, value) in data.enumerated() { setWord(address + UInt64(index * 4), value) }
        identified[kind] = data
      }
    case 9:
      if words[10] & 0xff != 7 {
        fail("admin-command-outside-driver-set")
        status = 2
      }
    case 5:
      // One I/O queue pair, physically contiguous, on the driver's page.
      guard words[10] & 0xffff == 1, !completionCreated else {
        status = 0x101
        break
      }
      guard words[10] >> 16 <= shape.queueLimit, words[10] >> 16 >= 1, words[11] & 1 != 0 else {
        status = 0x102
        break
      }
      if address != pages.completion { fail("queue-outside-driver-pages") }
      if words[11] & 2 != 0 { fail("controller-configuration-malformed") }
      completionCreated = true
      queues[1].depth = Int(words[10] >> 16) + 1
      queues[1].completion = address
    case 1:
      guard words[10] & 0xffff == 1, !queues[1].created else {
        status = 0x101
        break
      }
      guard completionCreated, words[11] >> 16 == 1 else {
        status = 0x100
        break
      }
      guard Int(words[10] >> 16) + 1 == queues[1].depth, words[11] & 1 != 0 else {
        status = 0x102
        break
      }
      if address != pages.submission { fail("queue-outside-driver-pages") }
      queues[1].submission = address
      queues[1].created = true
    default:
      fail("admin-command-outside-driver-set")
      status = 1
    }
    post(Waiting(queue: 0, command: command, status: status, result: 0, forgiving: forgiving))
  }

  /// The memory a read or write of `bytes` would touch, from its PRPs
  /// (NVM Express Base 2.0 section 4.1.1).
  private func transfer(_ words: [UInt32], bytes: UInt64) -> (
    chunks: [(UInt64, UInt64)], list: UInt64?
  )? {
    let first = UInt64(words[6]) | UInt64(words[7]) << 32
    let second = UInt64(words[8]) | UInt64(words[9]) << 32
    guard first & 3 == 0 else { return nil }
    let head = min(bytes, 4096 - (first & 4095))
    var chunks = [(first, head)]
    var left = bytes - head
    if left == 0 { return second == 0 ? (chunks, nil) : nil }
    guard second != 0, second & 4095 == 0 else { return nil }
    if left <= 4096 {
      chunks.append((second, left))
      return (chunks, nil)
    }
    // One list page and no pointer to another.
    guard (left + 4095) / 4096 <= 512 else { return nil }
    var entry = second
    while left > 0 {
      let page = UInt64(word(entry)) | UInt64(word(entry + 4)) << 32
      guard page != 0, page & 4095 == 0 else { return nil }
      let size = min(left, 4096)
      chunks.append((page, size))
      left -= size
      entry += 8
    }
    return (chunks, second)
  }

  private func merged(_ spans: [(UInt64, UInt64)]) -> [(UInt64, UInt64)] {
    var result: [(UInt64, UInt64)] = []
    for span in spans where span.1 != 0 {
      if let last = result.last, last.0 &+ last.1 == span.0 {
        result[result.count - 1].1 += span.1
      } else {
        result.append(span)
      }
    }
    return result
  }

  private func io(_ words: [UInt32]) {
    let given = request
    request = nil
    let asked = given?.loose == true ? nil : given
    var list: UInt64?
    let opcode = words[0] & 0xff
    let blockBytes = UInt64(1) << UInt64(min(shape.blockShift, 20))
    if words[1] != selected { fail("command-to-other-namespace") }
    func range(_ lba: UInt64, _ blocks: UInt64) {
      if lba >= shape.size || blocks > shape.size - lba { fail("command-outside-namespace") }
    }
    func ownList(_ page: UInt64) {
      if !pages.lists.contains(page) { fail("prp-list-outside-list-pages") }
      if live.values.contains(where: { $0.list == page }) { fail("prp-list-shared-between-commands") }
      list = page
    }
    let lba = UInt64(words[10]) | UInt64(words[11]) << 32
    let blocks = UInt64(words[12] & 0xffff) + 1
    switch opcode {
    case 0:
      if given?.loose != true, asked?.operation != .flush { fail("command-differs-from-request") }
    case 1, 2:
      let expected: [Operation] = opcode == 2 ? [.read] : [.write, .forced]
      if let asked {
        if !expected.contains(asked.operation) || asked.lba != lba || asked.blocks != blocks
          || words[12] & 0xbfff_0000 != 0
        {
          fail("command-differs-from-request")
        }
        if (words[12] >> 30) & 1 != (asked.operation == .forced ? 1 : 0) {
          fail("forced-access-differs-from-request")
        }
      }
      range(lba, blocks)
      if opcode == 1, shape.writeProtected { fail("write-to-read-only-namespace") }
      let bytes = blocks * blockBytes
      if shape.transferShift != 0, bytes > UInt64(4096) << UInt64(min(shape.transferShift, 40)) {
        fail("transfer-over-controller-limit")
      }
      guard let (chunks, page) = transfer(words, bytes: bytes) else {
        fail("prp-malformed")
        break
      }
      if let page { ownList(page) }
      for (address, size) in chunks {
        if touchesOwned(address, size) {
          fail("dma-into-driver-page")
        } else if !granted(address, size, writable: opcode == 2) {
          fail("dma-outside-grants")
        }
      }
      if let asked {
        let wanted = merged(asked.spans.map { ($0.address, $0.bytes) })
        let got = merged(chunks)
        if wanted.count != got.count || zip(wanted, got).contains(where: { $0 != $1 }) {
          fail("dma-differs-from-vectors")
        }
      }
    case 8:
      if let asked {
        if asked.operation != .zero || asked.lba != lba || asked.blocks != blocks
          || words[12] & 0xffff_0000 != 0
        {
          fail("command-differs-from-request")
        }
      }
      range(lba, blocks)
      if shape.writeProtected { fail("write-to-read-only-namespace") }
      if !shape.writeZeroesOffered { fail("write-zeroes-not-offered") }
    case 9:
      let page = UInt64(words[6]) | UInt64(words[7]) << 32
      if shape.optional & 4 == 0 { fail("dataset-management-not-offered") }
      if shape.writeProtected { fail("write-to-read-only-namespace") }
      guard page & 4095 == 0, words[10] & 0xff == 0, words[11] == 4 else {
        fail("command-differs-from-request")
        break
      }
      ownList(page)
      let length = UInt64(word(page + 4))
      let start = UInt64(word(page + 8)) | UInt64(word(page + 12)) << 32
      if let asked {
        if asked.operation != .discard || asked.lba != start || asked.blocks != length {
          fail("command-differs-from-request")
        }
      }
      range(start, max(1, length))
      if shape.commandSetLimits {
        if shape.rangeLimit != 0, length > UInt64(shape.rangeLimit) {
          fail("discard-over-controller-limit")
        }
        if shape.totalLimit != 0, length > shape.totalLimit { fail("discard-over-controller-limit") }
      }
    default:
      fail("command-outside-the-driver-set")
    }
    if given == nil { fail("command-without-request") }
    let command = accept(words, queue: 1, id: given?.id ?? 0, list: list)
    lastUsedList = list != nil
    edges.insert(list == nil ? "prp:direct" : "prp:list")
    waiting.append(Waiting(queue: 1, command: command, status: 0, result: 0, forgiving: false))
  }

  /// Posts the completions of the I/O commands executed so far.
  func deliver(reversed: Bool) {
    let batch = reversed ? waiting.reversed() : waiting
    waiting = []
    for item in batch { post(item) }
  }

  private func post(_ item: Waiting) {
    let ordinal = postings
    postings += 1
    guard let entry = live[item.command] else { return }
    let index = item.queue
    let depth = queues[index].depth
    var command = item.command
    var status = item.status
    var head = UInt32(queues[index].fetchHead)
    var queue = queues[index].id
    var impossible = false
    var visible = true
    var copies = 1
    var removed = item.command
    var honestHead = true
    if let (lie, argument) = lies[ordinal] {
      var told = true
      switch lie {
      case .status:
        status = UInt16(argument % 0x7ff) + 1
        if entry.admin, !item.forgiving { adminFailed = true }
      case .unknownCommand:
        command &+= UInt16(truncatingIfNeeded: argument) | 1
        while live[command] != nil { command &+= 1 }
        impossible = true
      case .otherQueue:
        queue += 1 + argument % 3
        impossible = true
      case .headOutsideQueue:
        head = UInt32(depth) + argument % 100
        impossible = true
      case .headBeyondTail:
        let pending = (queues[index].tail - queues[index].reportedHead + depth) % depth
        let room = depth - 1 - pending
        if room > 0 {
          head = UInt32((queues[index].tail + 1 + Int(argument) % room) % depth)
          impossible = true
        } else {
          told = false
        }
      case .headStale:
        if entry.ordinal > queues[index].reported {
          head = UInt32(queues[index].reportedHead)
          honestHead = false
          impossible = true
        } else {
          told = false
        }
      case .twice: copies = 2
      case .otherCommand:
        let others = live.filter { $0.key != item.command && $0.value.admin == entry.admin }
          .keys.sorted()
        if others.isEmpty {
          told = false
        } else {
          command = others[Int(argument) % others.count]
          removed = command
        }
      case .never:
        if entry.admin { adminFailed = true }
        lied = true
        edges.insert("lie:never")
        if entry.admin { adminLied = true }
        return
      case .otherPhase: visible = false
      case .fatal: failed = true
      case .notReady: down = true
      }
      if told {
        lied = true
        edges.insert("lie:\(lie)")
        if entry.admin {
          adminLied = true
          if impossible || !visible { adminFailed = true }
        }
      }
    }
    for copy in 0..<copies {
      // A full completion queue takes no entry.
      guard (queues[index].postTail + 1) % depth != queues[index].driverHead else { break }
      let second = copy == 1
      let at = queues[index].completion + UInt64(queues[index].postTail * 16)
      setWord(at, item.result)
      setWord(at + 4, 0)
      setWord(at + 8, head | queue << 16)
      setWord(
        at + 12,
        UInt32(command) | (visible ? queues[index].phase : queues[index].phase ^ 1) << 16
          | UInt32(status) << 17)
      queues[index].postTail += 1
      if queues[index].postTail == depth {
        queues[index].postTail = 0
        queues[index].phase ^= 1
      }
      guard visible else { continue }
      if item.forgiving, !impossible, !second, commandSetLimitsCompletion == nil {
        commandSetLimitsCompletion = status
      }
      if impossible || second {
        if !entry.admin, impossibleAfter == nil { impossibleAfter = outcomes.count }
        if entry.admin, impossible { adminFailed = true }
        continue
      }
      if let done = live.removeValue(forKey: removed), !done.admin {
        outcomes.append((done.id, status))
      }
      if honestHead {
        queues[index].reportedHead = Int(head)
        queues[index].reported = queues[index].fetched
      }
    }
  }
}
