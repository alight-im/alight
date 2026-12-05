import FuzzCore
import NVMeDriver
import TarwinBlockWire
import TarwinIPC

/// `NVMeController` against a controller and a client that are not honest
/// (Tarwin sections 25.2 and 30: a device and a block client are both
/// outside what the driver may trust; section 34 asks for the negative
/// coverage).
///
/// The input is the controller's shape (capabilities, Identify data, the
/// namespaces it lists), which completions it lies at and how, and the
/// steps of a client: block requests whose records and vector lists are
/// sound, wrong in one way, or raw, and polls.
public enum NvmeControllerFuzz: FuzzTarget {
  public static let name = "nvme-controller"
  public static let surface = "nvme-controller-and-block-requests"
  public static let maximumInputBytes = 160
  public static let failureVocabulary = [
    // What the controller saw.
    "access-outside-driver-pages", "register-outside-bar", "write-to-read-only-register",
    "doorbell-outside-queues", "doorbell-before-queue-created", "doorbell-outside-queue",
    "controller-configuration-malformed", "shutdown-with-commands-outstanding",
    "command-malformed", "command-identifier-reused", "identify-outside-identify-page",
    "admin-command-outside-driver-set", "queue-outside-driver-pages",
    "command-to-other-namespace", "command-differs-from-request",
    "forced-access-differs-from-request", "command-outside-namespace",
    "write-to-read-only-namespace", "transfer-over-controller-limit", "prp-malformed",
    "prp-list-outside-list-pages", "prp-list-shared-between-commands", "dma-into-driver-page",
    "dma-outside-grants", "dma-differs-from-vectors", "write-zeroes-not-offered",
    "dataset-management-not-offered", "discard-over-controller-limit",
    "command-outside-the-driver-set", "command-without-request", "vector-read-outside-grants",
    // What the driver made of it.
    "sound-controller-refused", "unusable-controller-started", "started-on-absent-namespace",
    "started-over-failed-admin-command", "limits-differ-from-identify",
    "transfer-limit-over-controller", "discard-limit-over-controller",
    "sound-request-refused", "malformed-request-accepted", "refused-request-reached-device",
    "accepted-request-not-submitted", "completion-differs-from-device",
    "impossible-completion-accepted", "completion-fields-differ", "request-lost",
    "touched-controller-after-fault", "completion-after-fault", "sound-shutdown-refused",
    "shutdown-left-controller-enabled",
  ]

  public static func seeds() -> [[UInt8]] { NvmeSeeds.controller() }

  static let ownPages: UInt64 = 0x10000
  static let small = NvmeDevice.Grant(base: 0x10_0000, bytes: 32 * 4096, writable: true)
  static let readOnly = NvmeDevice.Grant(base: 0x20_0000, bytes: 4 * 4096, writable: false)
  static let large = NvmeDevice.Grant(base: 0x100_0000, bytes: 1200 * 4096, writable: true)

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    var result = FuzzEvaluation(outcome: "refused")
    var shape = NvmeDevice.Shape()
    // Why a controller of this shape cannot be driven, and what leaves the
    // answer to the driver.
    var malformed: String?
    var doubt: String?
    func bad(_ why: String) { malformed = malformed ?? why }
    func unsure(_ why: String) { doubt = doubt ?? why }

    let flags = reader.u8()
    shape.nvmCommandSet = flags & 1 == 0
    shape.minimumPage = flags & 2 != 0 ? 1 : 0
    shape.enabledAlready = flags & 4 != 0
    shape.fatal = flags & 8 != 0
    shape.neverReady = flags & 16 != 0
    let reversed = flags & 32 != 0
    shape.commandSetLimits = flags & 128 == 0
    shape.doorbellStride = UInt32(reader.u8() & 3)
    if flags & 64 != 0 { shape.barBytes = 0x1000 + 2 * (4 << UInt64(shape.doorbellStride)) + 4 }
    let limit = reader.u8()
    shape.queueLimit = limit == 0 ? 1023 : UInt32(limit) - 1
    shape.version = [0x10400, 0x10100, 0x10000, 0x20000][Int(reader.u8()) % 4]
    let depthByte = reader.u8()
    let depth = depthByte == 0 ? 8 : Int(depthByte) % 67
    let epochByte = reader.u8()
    let epoch: UInt64 = epochByte == 0 ? 7 : epochByte == 1 ? 0 : UInt64(epochByte) << 33
    let listCount = [2, 0, 1, 3][Int(reader.u8()) % 4]
    shape.transferShift = reader.u8() % 12
    let submissionEntry = reader.u8()
    let completionEntry = reader.u8()
    if submissionEntry != 0 { shape.submissionEntry = submissionEntry }
    if completionEntry != 0 { shape.completionEntry = completionEntry }
    let count = reader.u8()
    shape.namespaceCount = count == 0 ? 4 : count == 1 ? 0 : UInt32(count)
    shape.optional = 0x0c ^ UInt16(reader.u8())
    let rangeLimit = reader.u8()
    shape.rangeLimit = rangeLimit == 0 ? 256 : rangeLimit == 1 ? 0 : UInt32(rangeLimit) * 3
    let totalLimit = reader.u8()
    shape.totalLimit =
      totalLimit == 0 ? UInt64(shape.rangeLimit) * 4 : totalLimit == 1 ? 0 : UInt64(totalLimit)
    // Mostly the conservative one-page ceiling, then growing WZSL values up
    // to far beyond what the sixteen-bit block count can ever admit.
    shape.zeroShift = [0, 0, 1, 3, 8, 20, 255, 2][Int(reader.u8()) % 8]
    let layout = reader.u8()
    shape.namespaces = Array([UInt32(1), 2, 5, 9].prefix([1, 2, 4, 0][Int(layout & 3)]))
    if layout & 4 != 0 { shape.namespaces.reverse() }
    if layout & 8 != 0 { shape.namespaces.append(.max) }
    let choice = reader.u8() % 4
    let size = reader.u8()
    shape.size = size == 0 ? 4096 : (UInt64(1) << UInt64(size % 40)) + UInt64(size)
    switch reader.u8() % 4 {
    case 1: shape.capacity = 0
    case 2: shape.capacity = shape.size + 1
    case 3: shape.capacity = max(1, shape.size / 2)
    default: shape.capacity = shape.size
    }
    let format = reader.u8()
    switch format & 7 {
    case 1: shape.blockShift = 12
    case 2: shape.blockShift = 10
    case 3: shape.blockShift = 8
    case 4: shape.blockShift = 13
    case 5: shape.metadataBytes = 8
    case 6: shape.protection = 1
    case 7: shape.formatted = 0x10
    default: break
    }
    if format & 16 != 0 {
      shape.formatted |= 1
      shape.formats = format & 32 != 0 ? 0 : 1
    }
    shape.writeProtected = reader.u8() & 1 != 0

    // NVM Express Base 2.0: sections 3.1.3 (registers), 3.3.1 (queue
    // sizes), 5.17 (Identify); NVM Command Set 1.0 section 4.1.5.
    if depth < 2 { bad("queue-of-one-entry") }
    if depth > 64 { unsure("queue-over-driver-limit") }
    if epoch == 0 { bad("epoch-zero") }
    if !shape.nvmCommandSet { bad("no-nvm-command-set") }
    if shape.minimumPage != 0 { bad("page-size") }
    if depth - 1 > Int(shape.queueLimit) { bad("queue-over-controller-limit") }
    if flags & 64 != 0 { bad("doorbells-outside-bar") }
    if shape.version < 0x10100 { unsure("version") }
    if shape.enabledAlready { unsure("enabled-already") }
    if shape.fatal { bad("fatal-status") }
    if shape.neverReady, !shape.enabledAlready { bad("never-ready") }
    if shape.submissionEntry & 15 > 6 || shape.submissionEntry >> 4 < 6 { bad("entry-size") }
    if shape.completionEntry & 15 > 4 || shape.completionEntry >> 4 < 4 { bad("entry-size") }
    if shape.namespaceCount == 0 { bad("no-namespace") }
    if layout & 4 != 0, shape.namespaces.count > 1 { bad("namespace-list") }
    if layout & 8 != 0 { bad("namespace-list") }
    var wanted: UInt32?
    switch choice {
    case 1: wanted = shape.namespaces.last
    case 2: wanted = 77
    case 3: wanted = nil
    default: wanted = shape.namespaces.first
    }
    if wanted == nil || wanted == 77 || wanted == .max { bad("namespace-not-listed") }
    if shape.capacity == 0 || shape.capacity > shape.size { bad("namespace-capacity") }
    if shape.formatted & 15 > shape.formats { bad("format-index") }
    if shape.blockShift < 9 { bad("block-size") }
    if shape.blockShift > 12 { unsure("block-size") }
    if shape.metadataBytes != 0 { unsure("metadata") }
    if shape.protection != 0 { unsure("protection") }
    if shape.formatted & 0xf0 != 0 { unsure("extended-format") }

    let lists = (0..<listCount).map { ownPages + UInt64(5 + $0) * 4096 }
    let pages = NvmeDevice.Pages(
      adminSubmission: ownPages, adminCompletion: ownPages + 4096, submission: ownPages + 8192,
      completion: ownPages + 12288, identify: ownPages + 16384, lists: lists)
    let device = NvmeDevice(shape: shape, pages: pages, grants: [small, readOnly, large])
    for _ in 0..<min(4, Int(reader.u8())) {
      let ordinal = Int(reader.u8())
      let kind = NvmeDevice.Lie.allCases[Int(reader.u8()) % NvmeDevice.Lie.allCases.count]
      device.lies[ordinal] = (kind, UInt32(reader.u16()))
    }
    guard
      let own = NVMePages(
        adminSubmission: pages.adminSubmission, adminCompletion: pages.adminCompletion,
        submission: pages.submission, completion: pages.completion, identify: pages.identify,
        prpLists: lists)
    else {
      result.fail("sound-controller-refused")
      return result
    }
    var listed: [UInt32] = []
    do {
      var controller = try NVMeController.start(device, pages: own, depth: depth, epoch: epoch) {
        listed = $0
        return wanted
      }
      result.outcome = "started"
      result.edge("outcome:started")
      device.selected = controller.namespace
      if let malformed {
        result.edge("start:malformed:\(malformed)")
        result.fail("unusable-controller-started")
      } else if let doubt {
        result.edge("start:undecided:\(doubt):true")
      } else {
        result.edge("start:sound")
      }
      result.require(!device.adminFailed, "started-over-failed-admin-command")
      started(&controller, device, wanted: wanted, listed: listed, &result)
      var client = Client(
        device: device, epoch: epoch, depth: depth, reversed: reversed,
        blockBytes: UInt64(controller.limits.blockBytes), capacity: controller.limits.capacity,
        limits: controller.limits, transferBytes: controller.maxTransferBytes,
        discardBlocks: UInt64(controller.maxDiscardBlocks),
        zeroBlocks: effectiveZeroes(device).blocks)
      var steps = 0
      while !reader.exhausted, steps < 16 {
        steps += 1
        client.step(&controller, &reader, &result)
      }
      client.finish(&controller, &result)
    } catch {
      result.edge("start:error:\(error)")
      if let malformed {
        result.edge("start:malformed:\(malformed)")
      } else if let doubt {
        result.edge("start:undecided:\(doubt):false")
      } else if device.adminLied {
        result.edge("start:lied")
      } else {
        result.fail("sound-controller-refused")
      }
    }
    for failure in device.failures { result.fail(failure) }
    for edge in device.edges { result.edge(edge) }
    return result
  }

  /// The Write Zeroes basis a correct driver derives from what it was
  /// actually told: a tolerated refusal of the command-set-specific page —
  /// the device's own answer without the limits, or a completion lied to
  /// status 1 or 2 — leaves the ONCS bit and the conservative one-page
  /// ceiling whatever the controller would have answered, and a driver that
  /// never asked at all is held to the page the controller honestly has.
  static func effectiveZeroes(_ device: NvmeDevice) -> (offered: Bool, blocks: UInt64) {
    var shape = device.shape
    if let completion = device.commandSetLimitsCompletion, [1, 2].contains(completion & 0x7ff) {
      shape.zeroShift = 0
    }
    return (shape.writeZeroesOffered, shape.zeroBlockLimit(blockShift: shape.blockShift))
  }

  /// What a started driver reports has to be what Identify said.
  static func started(
    _ controller: inout NVMeController, _ device: NvmeDevice, wanted: UInt32?, listed: [UInt32],
    _ result: inout FuzzEvaluation
  ) {
    let shape = device.shape
    result.require(
      wanted == controller.namespace && shape.namespaces.contains(controller.namespace)
        && listed.contains(controller.namespace), "started-on-absent-namespace")
    let limits = controller.limits
    let zeroes = effectiveZeroes(device)
    result.require(
      limits.capacity == shape.size && UInt64(limits.blockBytes) == 1 << UInt64(shape.blockShift)
        && limits.readOnly == shape.writeProtected && limits.zero == zeroes.offered
        && (!limits.discard || shape.optional & 4 != 0)
        && limits.discard == (controller.maxDiscardBlocks != 0)
        && UInt64(controller.maxZeroBlocks) == zeroes.blocks,
      "limits-differ-from-identify")
    if shape.transferShift != 0 {
      result.require(
        controller.maxTransferBytes <= 4096 << UInt64(shape.transferShift),
        "transfer-limit-over-controller")
    }
    if limits.discard, shape.commandSetLimits {
      let most = UInt64(controller.maxDiscardBlocks)
      result.require(
        (shape.rangeLimit == 0 || most <= UInt64(shape.rangeLimit))
          && (shape.totalLimit == 0 || most <= shape.totalLimit), "discard-limit-over-controller")
    }
    result.edge("disk:ro:\(limits.readOnly):zero:\(limits.zero):discard:\(limits.discard)")
    if limits.zero {
      result.edge(
        shape.optional & 8 != 0
          ? (shape.commandSetLimits && shape.zeroShift != 0 ? "zero-source:both" : "zero-source:oncs")
          : "zero-source:wzsl")
      result.edge("zero-ceiling:\(zeroes.blocks >= 65536 ? "capped" : "page")")
    }
    result.edge("lists:\(device.pages.lists.count)")
  }

  /// A block client and the account of what it was promised.
  struct Client {
    let device: NvmeDevice
    let epoch: UInt64
    let depth: Int
    let reversed: Bool
    let blockBytes: UInt64
    let capacity: UInt64
    let limits: BlockLimits
    let transferBytes: UInt64
    let discardBlocks: UInt64
    /// The ceiling a correct driver derives from Identify, independent of
    /// what this driver reports, so an oversized ceiling cannot hide the
    /// refusal a request beyond the real one is owed.
    let zeroBlocks: UInt64
    var next: UInt64 = 1
    var outstanding: [UInt64] = []
    /// Requests the driver still holds one of its list pages for.
    var holding: Set<UInt64> = []
    var returned = 0
    var dead = false

    mutating func step(
      _ controller: inout NVMeController, _ reader: inout FuzzBytes, _ result: inout FuzzEvaluation
    ) {
      let kind = reader.u8()
      switch kind % 8 {
      case 5: poll(&controller, times: 1, &result)
      case 7: poll(&controller, times: 3, &result)
      default: submit(&controller, kind, &reader, &result)
      }
    }

    mutating func poll(
      _ controller: inout NVMeController, times: Int, _ result: inout FuzzEvaluation
    ) {
      device.deliver(reversed: reversed)
      for _ in 0..<times {
        let before = (device.stores, device.doorbells)
        do {
          guard let done = try controller.poll() else { break }
          result.require(!dead, "completion-after-fault")
          result.require(done.epoch == epoch && done.queue == 0, "completion-fields-differ")
          if let limit = device.impossibleAfter {
            result.require(returned < limit, "impossible-completion-accepted")
          }
          if returned < device.outcomes.count, device.outcomes[returned].id == done.id,
            (device.outcomes[returned].status == 0) == (done.status == .ok),
            let index = outstanding.firstIndex(of: done.id)
          {
            outstanding.remove(at: index)
            holding.remove(done.id)
            result.edge("completion:\(done.status)")
          } else {
            result.fail("completion-differs-from-device")
          }
          returned += 1
        } catch {
          result.edge("poll:\(error)")
          if dead {
            result.require(
              before == (device.stores, device.doorbells), "touched-controller-after-fault")
          }
          dead = true
          break
        }
      }
    }

    mutating func submit(
      _ controller: inout NVMeController, _ kind: UInt8, _ reader: inout FuzzBytes,
      _ result: inout FuzzEvaluation
    ) {
      let place = reader.u8()
      let form = reader.u8()
      let raw = UInt64(reader.u16())
      let operation: NvmeDevice.Operation
      let code: UInt32
      switch kind % 8 {
      case 0: (operation, code) = (.read, 1)
      case 1: (operation, code) = (.write, 2)
      case 2: (operation, code) = (.forced, 4)
      case 3: (operation, code) = (.flush, 3)
      case 4: (operation, code) = kind & 8 == 0 ? (.zero, 6) : (.discard, 5)
      default: (operation, code) = (.read, 1)
      }
      let data = operation == .read || operation == .write || operation == .forced
      var blocks: UInt64
      switch place >> 4 {
      case 15: blocks = raw % 2048 + 1
      case 14: blocks = 0
      default: blocks = UInt64(place >> 4) + 1
      }
      var lba: UInt64
      switch place & 7 {
      case 0: lba = 0
      case 1: lba = capacity >= blocks ? capacity - blocks : 0
      case 2: lba = capacity >= blocks ? capacity - blocks + 1 : capacity
      case 3: lba = capacity
      case 4: lba = raw
      case 5: lba = raw << 20
      default: lba = raw % capacity
      }
      // Zeroing is sized against the controller's Write Zeroes ceiling one
      // time in four: under, exactly at and one beyond it.
      if operation == .zero, form & 3 != 0 {
        switch form & 3 {
        case 1: blocks = zeroBlocks > 1 ? zeroBlocks - 1 : 1
        case 2: blocks = zeroBlocks
        default: blocks = zeroBlocks + 1
        }
      }
      if operation == .flush { (lba, blocks) = (0, 0) }
      // The spans are laid out for the transfer the client meant.
      let meant = blocks &* blockBytes

      // The vector list and what it grants.
      var spans: [(address: UInt64, bytes: UInt64)] = []
      var list = NvmeControllerFuzz.readOnly.base
      var sound = true
      var wrong: String?
      var count: UInt32?
      let small = NvmeControllerFuzz.small.base
      let large = NvmeControllerFuzz.large.base
      let style = data ? form & 15 : 0
      if data {
        let whole = min(meant, 1100 * 4096)
        switch style {
        case 1:
          spans = [(small, min(whole, 4096))]
          if whole > 4096 { spans.append((small + 8 * 4096, min(whole - 4096, 20 * 4096))) }
        case 2:
          spans = [(small + 4096 - 512, min(whole, 512))]
          if whole > 512 { spans.append((small + 8192, min(whole - 512, 28 * 4096))) }
        case 3:
          spans = [(small + 2, whole)]
          sound = false
        case 4:
          spans = [(large, whole > 512 ? whole - 512 : whole + 512)]
          wrong = "vector-bytes"
        case 5:
          spans = [(NvmeControllerFuzz.ownPages + 8192, whole)]
          wrong = "vector-in-driver-page"
        case 6:
          spans = [(0x4000_0000, whole)]
          wrong = "vector-outside-grants"
        case 7:
          spans = [(NvmeControllerFuzz.readOnly.base + 4096, min(whole, 8192))]
          if operation == .read { wrong = "read-into-read-only-grant" } else { sound = false }
        case 8:
          spans = [(small, min(whole, 4096))]
          if whole > 4096 { spans.append((small, min(whole - 4096, 4096))) }
          sound = false
        case 9:
          spans = [(large, whole)]
          list = 0x5000_0000
          wrong = "list-outside-grants"
        case 10:
          spans = [(large, whole)]
          list = NvmeControllerFuzz.ownPages + 12288
          wrong = "list-in-driver-page"
        case 11:
          var left = whole
          var page: UInt64 = 0
          while left > 0, page < 550 {
            spans.append((large + page * 8192, min(left, 4096)))
            left -= min(left, 4096)
            page += 1
          }
        case 12:
          spans = [(large, whole)]
          list += 4
          sound = false
        case 13:
          spans = [(small + 1024, min(whole, 1024)), (small + 3 * 4096, whole)]
          sound = false
        case 14:
          spans = [(large, whole), (large + 300 * 4096, 0)]
          wrong = "empty-vector"
        case 15:
          spans = [(large, whole)]
          count = 0
          wrong = "no-vector"
        default: spans = [(large, whole)]
        }
        if list != NvmeControllerFuzz.ownPages + 12288 {
          for (index, span) in spans.enumerated() {
            let at = list & ~3 + UInt64(index * 16)
            device.setWord(at, UInt32(truncatingIfNeeded: span.address))
            device.setWord(at + 4, UInt32(span.address >> 32))
            device.setWord(at + 8, UInt32(truncatingIfNeeded: span.bytes))
            device.setWord(at + 12, 0)
          }
        }
      }

      // The record (the block wire's request record).
      var id = next
      next += 1
      switch (form >> 4) & 3 {
      case 1: id = 0
      case 2: id = outstanding.first ?? id
      default: break
      }
      var recordEpoch = epoch
      if form >> 6 == 2 { recordEpoch ^= 1 << 40 }
      // One bit of the record is not what the client meant. In a field the
      // harness reads, the request is the one the record now states; in
      // any other word the answer is left to the driver.
      var loose = false
      var flipped: (word: Int, bit: UInt32)?
      if kind % 8 == 6 {
        let word = Int(raw) % 32
        let bit = UInt64(1) << ((raw >> 8) % 32)
        let high = word & 1 == 1 ? bit << 32 : bit
        switch word {
        case 2, 3: id ^= high
        case 4, 5: recordEpoch ^= high
        case 6, 7: if operation == .flush { loose = true } else { lba ^= high }
        case 8, 9: if operation == .flush { loose = true } else { blocks ^= high }
        default: loose = true
        }
        if loose { flipped = (word, UInt32((raw >> 8) % 32)) }
      }
      if id == 0 { wrong = wrong ?? "identifier-zero" }
      if outstanding.contains(id) { wrong = wrong ?? "identifier-outstanding" }
      if recordEpoch != epoch { wrong = wrong ?? "other-epoch" }
      let bytes = blocks &* blockBytes
      let inRange = blocks != 0 && lba < capacity && blocks <= capacity - lba
      if data, spans.reduce(0, { $0 + $1.bytes }) != bytes, wrong == nil { sound = false }
      if blocks > UInt64(UInt32.max) { sound = false }
      var record = RingRecord()
      record.words[0] = 1 | code << 16 | 4 << 24
      record.words[2] = UInt32(truncatingIfNeeded: id)
      record.words[3] = UInt32(id >> 32)
      record.words[4] = UInt32(truncatingIfNeeded: recordEpoch)
      record.words[5] = UInt32(recordEpoch >> 32)
      record.words[6] = UInt32(truncatingIfNeeded: lba)
      record.words[7] = UInt32(lba >> 32)
      record.words[8] = UInt32(truncatingIfNeeded: blocks)
      record.words[9] = UInt32(blocks >> 32)
      if data {
        record.words[10] = UInt32(truncatingIfNeeded: list)
        record.words[11] = UInt32(list >> 32)
        record.words[12] = count ?? UInt32(spans.count)
      }
      if let flipped {
        record.words[flipped.word] ^= 1 << flipped.bit
        sound = false
        wrong = nil
      }

      // What has to happen to it.
      if operation != .flush, !inRange { wrong = wrong ?? "outside-capacity" }
      let writes = operation != .read && operation != .flush
      if writes, limits.readOnly { wrong = wrong ?? "read-only" }
      if operation == .zero, !limits.zero { wrong = wrong ?? "zero-not-offered" }
      if operation == .discard, !limits.discard { wrong = wrong ?? "discard-not-offered" }
      let pageCount = spans.reduce(0) {
        $0 + (($1.address & 4095) + $1.bytes + 4095) / 4096
      }
      let most: UInt64 = device.pages.lists.isEmpty ? 2 : 513
      if data, pageCount > most || bytes > transferBytes { sound = false }
      if operation == .zero, blocks > zeroBlocks { sound = false }
      if operation == .discard, blocks > discardBlocks { sound = false }
      let needsList = operation == .discard || pageCount > 2
      if needsList, holding.count >= device.pages.lists.count { sound = false }
      if outstanding.count >= depth - 1 || device.lied || dead { sound = false }
      if BlockRequest(record: record, epoch: epoch, queue: 0) == nil, wrong == nil, sound {
        // The harness and the block wire disagree on the record; nothing
        // can be asked of the driver for it.
        result.edge("record:foreign")
        sound = false
      }

      device.request = NvmeDevice.Request(
        id: id, operation: operation, lba: lba, blocks: blocks, spans: spans, loose: loose)
      let before = (device.commandsSeen, device.stores, device.doorbells)
      let label = "\(operation):\(style)"
      do {
        try controller.submit(
          record, allows: { device.granted($0, $1, writable: $2) },
          readVector: { address in
            guard device.granted(address, 16, writable: false) else {
              result.fail("vector-read-outside-grants")
              return nil
            }
            return BlockDmaVector(
              address: UInt64(device.word(address)) | UInt64(device.word(address + 4)) << 32,
              bytes: device.word(address + 8))
          })
        result.edge("submit:\(label):accepted")
        if let wrong {
          result.edge("request:malformed:\(wrong)")
          result.fail("malformed-request-accepted")
        }
        result.require(!dead, "touched-controller-after-fault")
        result.require(device.commandsSeen == before.0 + 1, "accepted-request-not-submitted")
        outstanding.append(id)
        if loose ? device.lastUsedList : needsList { holding.insert(id) }
      } catch {
        result.edge("submit:\(label):\(error)")
        if let wrong { result.edge("request:malformed:\(wrong)") }
        result.require(device.commandsSeen == before.0, "refused-request-reached-device")
        if dead {
          result.require(
            before.1 == device.stores && before.2 == device.doorbells,
            "touched-controller-after-fault")
        }
        if wrong == nil, sound { result.fail("sound-request-refused") }
        if case NVMeError.device = error { dead = true }
        if case NVMeError.protocolFault = error { dead = true }
      }
      device.request = nil
    }

    /// Everything an honest controller completed reaches the client, and a
    /// driver with nothing outstanding shuts its controller down.
    mutating func finish(_ controller: inout NVMeController, _ result: inout FuzzEvaluation) {
      for _ in 0..<4 where !dead { poll(&controller, times: depth, &result) }
      if !device.lied, !dead { result.require(outstanding.isEmpty, "request-lost") }
      let idle = outstanding.isEmpty && !dead
      do {
        try controller.shutdown(timeoutNs: 2_000_000_000)
        result.edge("shutdown:done")
        result.require(device.register(20) & 1 == 0, "shutdown-left-controller-enabled")
      } catch {
        result.edge("shutdown:\(error)")
        if idle, !device.lied { result.fail("sound-shutdown-refused") }
      }
    }
  }
}
