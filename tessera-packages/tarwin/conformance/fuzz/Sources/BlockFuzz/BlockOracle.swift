import TarwinBlock
import TarwinBlockWire

/// The section 20.2 ordering and admission rule written as a full rescan.
/// The fuzz harness compares every public scheduler decision with this
/// deliberately unindexed model; the production queue's trees and counters
/// are only an implementation detail.
struct BlockScheduleOracle {
  struct Entry {
    var command: BlockCommand
    var id: UInt64
    var issued = false
    var replay = false
    var rivalMark: UInt64 = 0
    var rivalPresent = false
  }

  let queueCount: UInt32
  let depth: UInt32
  let pendingLimit: Int
  let shareWindow: UInt64
  var entries: [Entry] = []
  var lowMark: [UInt32: UInt64] = [:]
  var foregroundArrivals: UInt64 = 0
  var backgroundArrivals: UInt64 = 0
  var bandwidthForeground: UInt64 = 0
  var bandwidthBackground: UInt64 = 0
  var epoch: UInt64 = 1
  var nextId: UInt64 = 1
  var offline = false

  init(queueCount: UInt32, depth: UInt32, pendingLimit: Int, blockBytes: UInt32) {
    self.queueCount = queueCount
    self.depth = depth
    self.pendingLimit = pendingLimit
    self.shareWindow = max(64, (UInt64(64) << 20) / UInt64(max(blockBytes, 1)))
  }

  static func rank(_ qos: IoQos) -> Int {
    switch qos {
    case .deadline: return 5
    case .interactive: return 4
    case .initiated: return 3
    case .standard: return 2
    case .utility: return 1
    case .background: return 0
    }
  }

  static func barrier(_ command: BlockCommand) -> Bool { command.op == .flush }

  static func conflicts(_ first: BlockCommand, _ second: BlockCommand) -> Bool {
    if barrier(first) || barrier(second) { return true }
    if first.op == .read && second.op == .read { return false }
    if first.lba <= second.lba { return second.lba - first.lba < first.blocks }
    return first.lba - second.lba < second.blocks
  }

  static func supportsShape(
    limits: BlockLimits, op: BlockOp, lba: UInt64, blocks: UInt64, zone: ZoneAction
  ) -> Bool {
    guard (op == .zone) == (zone != .none) else { return false }
    if op == .flush { return limits.flush && lba == 0 && blocks == 0 }
    guard blocks != 0, lba < limits.capacity, blocks <= limits.capacity - lba else { return false }
    if op == .read { return true }
    if limits.readOnly { return false }
    switch op {
    case .write: return true
    case .fua: return limits.fua
    case .discard: return limits.discard
    case .zero: return limits.zero
    case .atomic:
      return limits.atomicUnit != 0 && blocks == UInt64(limits.atomicUnit)
        && lba % UInt64(limits.atomicUnit) == 0
    case .zone:
      return limits.zoneBlocks != 0 && lba % limits.zoneBlocks == 0
        && blocks == min(limits.zoneBlocks, limits.capacity - lba)
    default: return false
    }
  }

  func accepts(_ command: BlockCommand, limits: BlockLimits) -> Bool {
    if offline || command.queue >= queueCount || entries.count >= pendingLimit || nextId == 0 {
      return false
    }
    if command.op == .flush {
      if command.lba != 0 || command.blocks != 0 { return false }
    } else if command.blocks == 0 { return false }
    guard (command.op == .zone) == (command.zone != .none) else { return false }
    return Self.supportsShape(
      limits: limits, op: command.op, lba: command.lba, blocks: command.blocks,
      zone: command.zone)
  }

  mutating func enqueue(_ command: BlockCommand, limits: BlockLimits) -> UInt64 {
    guard accepts(command, limits: limits) else { return 0 }
    let id = nextId
    nextId &+= 1
    entries.append(Entry(command: command, id: id))
    if Self.rank(command.qos) >= Self.rank(.initiated) { foregroundArrivals &+= 1 }
    if command.qos == .background { backgroundArrivals &+= 1 }
    return id
  }

  var foregroundCount: Int {
    entries.reduce(0) { $0 + (Self.rank($1.command.qos) >= Self.rank(.initiated) ? 1 : 0) }
  }
  var backgroundCount: Int {
    entries.reduce(0) { $0 + ($1.command.qos == .background ? 1 : 0) }
  }

  private func blocked(_ entry: Entry) -> Bool {
    entries.contains { earlier in
      earlier.id < entry.id
        && (Self.conflicts(earlier.command, entry.command)
          || (entry.replay && earlier.replay && !earlier.issued))
    }
  }

  func next(_ lane: UInt32) -> UInt64 {
    if offline || lane >= queueCount { return 0 }
    let mine = entries.filter { $0.command.queue == lane }
    let active = mine.filter(\.issued)
    if active.count >= Int(depth) { return 0 }
    let lowInFlight = active.contains {
      $0.command.qos == .utility || $0.command.qos == .background
    }
    let foreground = foregroundCount != 0
    let measured = bandwidthForeground != 0 || bandwidthBackground != 0
    let threshold = bandwidthForeground / 7 + (bandwidthForeground % 7 == 0 ? 0 : 1)
    let throttled = foreground && measured && bandwidthBackground >= threshold
    let belowFloor = foreground && measured && bandwidthBackground < threshold
    let pendingBackground = mine.contains { !$0.issued && $0.command.qos == .background }

    // A foreground operation accepted before the last lower-class request
    // left this lane has already had the one wait section 20.2 allows.
    let mark = lowMark[lane] ?? 0
    var hadItsWait = false
    for qos in [IoQos.deadline, .interactive, .initiated] {
      let ready = mine.filter {
        !$0.issued && !$0.replay && $0.command.qos == qos && !blocked($0)
      }
      if let oldest = ready.min(by: { $0.id < $1.id }), oldest.id <= mark {
        hadItsWait = true
      }
    }
    let deficit = pendingBackground && !lowInFlight && belowFloor && !hadItsWait

    var best: UInt64 = 0
    var bestRank = -1
    for entry in mine where !entry.issued {
      let qos = entry.command.qos
      if !entry.replay {
        if (qos == .utility || qos == .background) && lowInFlight { continue }
        let awaited = entries.contains {
          $0.id > entry.id && Self.conflicts(entry.command, $0.command)
        }
        if qos == .background && throttled && !awaited { continue }
        if deficit && depth > 1 && qos != .background && active.count + 1 >= Int(depth) {
          continue
        }
      }
      if blocked(entry) { continue }
      var score = entry.replay ? 11 : Self.rank(qos) * 2
      if deficit && depth == 1 && qos == .background && !entry.replay { score = 9 }
      if score > bestRank || (score == bestRank && (best == 0 || entry.id < best)) {
        best = entry.id
        bestRank = score
      }
    }
    return best
  }

  mutating func markIssued(_ id: UInt64) {
    guard let at = entries.firstIndex(where: { $0.id == id }) else { return }
    entries[at].issued = true
    if entries[at].command.qos == .background {
      entries[at].rivalPresent = foregroundCount != 0
      entries[at].rivalMark = foregroundArrivals
    } else {
      entries[at].rivalPresent = backgroundCount != 0
      entries[at].rivalMark = backgroundArrivals
    }
  }

  private static func saturatingAdd(_ value: UInt64, _ amount: UInt64) -> UInt64 {
    let (sum, overflow) = value.addingReportingOverflow(amount)
    return overflow ? UInt64.max : sum
  }

  private mutating func account(_ entry: Entry) {
    let blocks = entry.command.blocks
    guard blocks != 0 else { return }
    if entry.command.qos == .background {
      guard entry.rivalPresent || foregroundCount != 0 || entry.rivalMark != foregroundArrivals
      else { return }
      bandwidthBackground = Self.saturatingAdd(bandwidthBackground, blocks)
    } else if Self.rank(entry.command.qos) >= Self.rank(.initiated) {
      guard entry.rivalPresent || backgroundCount != 0 || entry.rivalMark != backgroundArrivals
      else { return }
      bandwidthForeground = Self.saturatingAdd(bandwidthForeground, blocks)
    } else {
      return
    }
    while bandwidthForeground >= shareWindow || bandwidthBackground >= shareWindow
      || bandwidthForeground + bandwidthBackground >= shareWindow
    {
      bandwidthForeground /= 2
      bandwidthBackground /= 2
    }
  }

  func canComplete(_ lane: UInt32, epoch: UInt64, id: UInt64) -> Bool {
    guard !offline, epoch == self.epoch,
      let entry = entries.first(where: { $0.id == id })
    else { return false }
    return entry.issued && entry.command.queue == lane
  }

  @discardableResult
  mutating func complete(_ lane: UInt32, epoch: UInt64, id: UInt64) -> Bool {
    guard canComplete(lane, epoch: epoch, id: id),
      let at = entries.firstIndex(where: { $0.id == id })
    else { return false }
    let entry = entries[at]
    account(entry)
    if entry.command.qos == .utility || entry.command.qos == .background {
      lowMark[entry.command.queue] = nextId &- 1
    }
    entries.remove(at: at)
    return true
  }

  @discardableResult
  mutating func restart() -> Bool {
    guard !offline, epoch != UInt64.max else { return false }
    epoch &+= 1
    for at in entries.indices {
      entries[at].issued = false
      entries[at].replay = true
    }
    return true
  }

  mutating func removeAll() -> [UInt64] {
    offline = true
    let ids = entries.map(\.id)
    entries.removeAll()
    return ids
  }
}
