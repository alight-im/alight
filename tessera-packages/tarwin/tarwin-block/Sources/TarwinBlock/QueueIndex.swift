import TarwinBlockWire

// The scheduler's index over its fixed slab. Every structure is threaded
// through the slots themselves, so nothing here allocates and no operation
// walks the slab:
//
// - empty slots form a list;
// - live IDs hash into per-position buckets;
// - scheduled operations form one list in acceptance order;
// - reads and range-changing operations each sit in a tree keyed by first
//   LBA that also records the furthest end below every node, so the
//   operations overlapping a range are found without visiting the others;
// - each operation counts the earlier scheduled operations it conflicts
//   with, and becomes ready when that count reaches zero; it also counts
//   the later ones that wait on it;
// - ready operations sit in one tree per hardware queue and ready level,
//   ordered by ID, so the oldest of a level is its leftmost node. A level
//   is a QoS class, with Background work that later work waits on kept
//   apart, because the throttle treats the two differently;
// - flushes form a list: the oldest is the barrier later work waits behind;
// - pending replays form a list in acceptance order.
//
// Trees are treaps whose heap order comes from a mix of the operation ID, so
// their depth stays logarithmic whatever LBAs clients choose.

struct BlockLinks {
  var left: Int32 = -1
  var right: Int32 = -1
  var parent: Int32 = -1
}

enum BlockSet {
  /// Range tree: keyed by first LBA, then ID.
  case span
  /// Ready tree: keyed by ID.
  case turn
}

extension BlockQueue {
  /// Whether a slab of `slots` slots can hold the index for `queueCount`
  /// hardware queues.
  static func indexable(slots: Int, queueCount: UInt32) -> Bool {
    slots <= Int(Int32.max) && UInt64(queueCount) <= UInt64(slots)
  }

  mutating func prepareIndex() {
    var index = slots.count
    vacantHead = -1
    firstTerminal = -1
    lastTerminal = -1
    while index > 0 {
      index -= 1
      slots[index].blockers = 0
      slots[index].waiters = 0
      slots[index].span = BlockLinks()
      slots[index].turn = BlockLinks()
      slots[index].reach = 0
      slots[index].before = -1
      slots[index].after = -1
      slots[index].bucket = -1
      slots[index].laneActive = 0
      slots[index].laneLow = 0
      slots[index].laneBackground = 0
      slots[index].laneLowMark = 0
      for level in 0..<BlockQueue.readyLevels { setReadyRoot(index, level, -1) }
      slots[index].scheduled = false
      slots[index].chain = vacantHead
      vacantHead = Int32(index)
    }
  }

  // MARK: Empty slots and IDs

  /// The empty slot the next accepted operation takes.
  var vacant: Int? { vacantHead < 0 ? nil : Int(vacantHead) }

  func index(of id: UInt64) -> Int? {
    guard id != 0 else { return nil }
    var at = slots[Int(id % UInt64(slots.count))].bucket
    while at >= 0 {
      if slots[Int(at)].id == id { return Int(at) }
      at = slots[Int(at)].chain
    }
    return nil
  }

  private func remember(_ index: Int) {
    let home = Int(slots[index].id % UInt64(slots.count))
    slots[index].chain = slots[home].bucket
    slots[home].bucket = Int32(index)
  }

  /// Drop the slot's ID and return the slot to the empty list.
  private mutating func release(_ index: Int) {
    let home = Int(slots[index].id % UInt64(slots.count))
    var at = slots[home].bucket
    if at == Int32(index) {
      slots[home].bucket = slots[index].chain
    } else {
      while at >= 0 {
        let following = slots[Int(at)].chain
        if following == Int32(index) {
          slots[Int(at)].chain = slots[index].chain
          break
        }
        at = following
      }
    }
    slots[index].id = 0
    slots[index].state = .pending
    slots[index].replay = false
    slots[index].chain = vacantHead
    vacantHead = Int32(index)
  }

  /// Clear the scheduler identity of a slot whose completion has no client
  /// binding left in this structure.
  mutating func clearSchedulerIdentity(at index: Int) {
    guard slots[index].id != 0 else { return }
    unschedule(at: index)
    release(index)
  }

  /// Empty a port-backed slot once its reservation has been taken: the
  /// operation leaves scheduling, its ID stops resolving and the slot can
  /// carry another operation. The storage the index keeps at this position
  /// is untouched.
  mutating func vacate(at index: Int) {
    guard slots[index].id != 0 else { return }
    unschedule(at: index)
    leaveTerminal(at: index)
    release(index)
    slots[index].bytes = 0
    slots[index].reservation = nil
    slots[index].terminal = nil
    slots[index].cancelling = false
  }

  /// Mark a port-backed operation terminal and append it to the terminal
  /// release order. Terminal slots no longer occupy the acceptance-order
  /// index, so those two links carry this order instead; releasing any one
  /// of them, in or out of order, never scans the slab.
  mutating func finishTerminal(at index: Int, status: BlockStatus) {
    guard slots[index].id != 0, slots[index].terminal == nil else { return }
    if slots[index].scheduled { unschedule(at: index) }
    slots[index].terminal = status
    slots[index].before = lastTerminal
    slots[index].after = -1
    if lastTerminal >= 0 {
      slots[Int(lastTerminal)].after = Int32(index)
    } else {
      firstTerminal = Int32(index)
    }
    lastTerminal = Int32(index)
  }

  private mutating func leaveTerminal(at index: Int) {
    guard slots[index].terminal != nil else { return }
    let previous = slots[index].before
    let following = slots[index].after
    if previous >= 0 {
      slots[Int(previous)].after = following
    } else {
      firstTerminal = following
    }
    if following >= 0 {
      slots[Int(following)].before = previous
    } else {
      lastTerminal = previous
    }
    slots[index].before = -1
    slots[index].after = -1
  }

  // MARK: Lifecycle

  private func low(_ index: Int) -> Bool {
    slots[index].qos == .utility || slots[index].qos == .background
  }

  private func end(_ index: Int) -> UInt64 {
    let (sum, overflow) = slots[index].lba.addingReportingOverflow(slots[index].blocks)
    return overflow ? UInt64.max : sum
  }

  /// The range used when ordering against other writers. Zoned sequential
  /// writes share one write pointer across the whole zone even when their
  /// block ranges are disjoint, so their dependency range is the containing
  /// zone. Reads keep their exact range: reading disjoint bytes is not part
  /// of the write-pointer machine and may bypass independent writes.
  private func writeOrderingRange(at index: Int, from: UInt64, to: UInt64) -> (from: UInt64, to: UInt64) {
    let zoneBlocks = limits.zoneBlocks
    guard zoneBlocks != 0, usesZoneWriteOrdering(slots[index].op) else { return (from, to) }
    let zone = from / zoneBlocks
    let start = zone * zoneBlocks
    let length = min(zoneBlocks, limits.capacity - start)
    return (start, start + length)
  }

  /// Enter a freshly identified pending operation into scheduling.
  mutating func schedule(at index: Int) {
    vacantHead = slots[index].chain
    remember(index)
    slots[index].scheduled = true
    slots[index].blockers = 0
    slots[index].waiters = 0
    slots[index].span = BlockLinks()
    slots[index].turn = BlockLinks()
    slots[index].before = newest
    slots[index].after = -1
    if newest >= 0 { slots[Int(newest)].after = Int32(index) } else { oldest = Int32(index) }
    newest = Int32(index)
    count += 1
    if priority(slots[index].qos) >= priority(.initiated) {
      foreground += 1
      foregroundArrivals &+= 1
    }
    let lane = Int(slots[index].queue)
    if slots[index].qos == .background {
      slots[lane].laneBackground += 1
      background += 1
      backgroundArrivals &+= 1
    }

    if slots[index].op == .flush {
      slots[index].span.left = lastFlush
      if lastFlush >= 0 { slots[Int(lastFlush)].span.right = Int32(index) } else {
        firstFlush = Int32(index)
      }
      lastFlush = Int32(index)
    } else {
      // Everything scheduled is earlier than this operation.
      var earlier: UInt32 = 0
      let from = slots[index].lba
      let to = end(index)
      let writerRange = writeOrderingRange(at: index, from: from, to: to)
      overlapping(writeRoot, writerRange.from, writerRange.to) {
        earlier += 1
        awaitedBy($0, 1)
      }
      if slots[index].op == .read {
        readRoot = insert(readRoot, Int32(index), .span)
      } else {
        overlapping(readRoot, from, to) {
          earlier += 1
          awaitedBy($0, 1)
        }
        writeRoot = insert(writeRoot, Int32(index), .span)
      }
      slots[index].blockers = earlier
    }
    if slots[index].blockers == 0 { enterReady(index) }
  }

  /// The ready tree an operation waits in.
  private func level(_ index: Int) -> Int {
    if slots[index].qos == .background && slots[index].waiters > 0 { return 6 }
    return priority(slots[index].qos)
  }

  /// One more or one fewer later operation waits on this one's range. A
  /// ready Background operation changes level with its first and last
  /// waiter.
  private func awaitedBy(_ index: Int, _ change: Int32) {
    let ready =
      slots[index].qos == .background && slots[index].state == .pending
      && !slots[index].replay && slots[index].blockers == 0
    let lane = Int(slots[index].queue)
    let old = level(index)
    if change > 0 { slots[index].waiters += 1 } else { slots[index].waiters -= 1 }
    let new = level(index)
    guard ready, old != new else { return }
    setReadyRoot(lane, old, remove(readyRoot(lane, old), Int32(index), .turn))
    setReadyRoot(lane, new, insert(readyRoot(lane, new), Int32(index), .turn))
  }

  private func enterReady(_ index: Int) {
    let lane = Int(slots[index].queue)
    let level = level(index)
    setReadyRoot(lane, level, insert(readyRoot(lane, level), Int32(index), .turn))
  }

  /// Take a pending operation out of the structure it waits in.
  private mutating func leaveWaiting(_ index: Int) {
    if slots[index].replay {
      let previous = slots[index].turn.left
      let following = slots[index].turn.right
      if previous >= 0 { slots[Int(previous)].turn.right = following } else {
        firstReplay = following
      }
      if following >= 0 { slots[Int(following)].turn.left = previous } else {
        lastReplay = previous
      }
      slots[index].turn = BlockLinks()
    } else if slots[index].blockers == 0 {
      let lane = Int(slots[index].queue)
      let level = level(index)
      setReadyRoot(lane, level, remove(readyRoot(lane, level), Int32(index), .turn))
    }
  }

  /// Pending to issued.
  mutating func issue(at index: Int) {
    guard slots[index].scheduled, slots[index].state == .pending else { return }
    leaveWaiting(index)
    slots[index].state = .issued
    let lane = Int(slots[index].queue)
    slots[lane].laneActive += 1
    if low(index) { slots[lane].laneLow += 1 }
    if slots[index].qos == .background {
      slots[lane].laneBackground -= 1
      slots[index].rivalPresent = foreground > 0
      slots[index].rivalMark = foregroundArrivals
    } else {
      slots[index].rivalPresent = background > 0
      slots[index].rivalMark = backgroundArrivals
    }
  }

  mutating func unschedule(at index: Int) {
    guard slots[index].scheduled else { return }
    let lane = Int(slots[index].queue)
    if slots[index].state == .pending {
      leaveWaiting(index)
      if slots[index].qos == .background { slots[lane].laneBackground -= 1 }
    } else {
      slots[lane].laneActive -= 1
      if low(index) {
        slots[lane].laneLow -= 1
        slots[lane].laneLowMark = lastId
      }
    }
    let previous = slots[index].before
    let following = slots[index].after
    if previous >= 0 { slots[Int(previous)].after = following } else { oldest = following }
    if following >= 0 { slots[Int(following)].before = previous } else { newest = previous }
    slots[index].before = -1
    slots[index].after = -1
    slots[index].scheduled = false
    count -= 1
    if priority(slots[index].qos) >= priority(.initiated) { foreground -= 1 }
    if slots[index].qos == .background { background -= 1 }

    if slots[index].op == .flush {
      let earlier = slots[index].span.left
      let later = slots[index].span.right
      if earlier >= 0 { slots[Int(earlier)].span.right = later } else { firstFlush = later }
      if later >= 0 { slots[Int(later)].span.left = earlier } else { lastFlush = earlier }
      slots[index].span = BlockLinks()
      return
    }
    let reading = slots[index].op == .read
    if reading {
      readRoot = remove(readRoot, Int32(index), .span)
    } else {
      writeRoot = remove(writeRoot, Int32(index), .span)
    }
    // Later operations that waited on this one have one conflict fewer;
    // earlier ones it waited on have one waiter fewer.
    let id = slots[index].id
    let from = slots[index].lba
    let to = end(index)
    let writerRange = writeOrderingRange(at: index, from: from, to: to)
    overlapping(writeRoot, writerRange.from, writerRange.to) { part($0, from: id) }
    if !reading { overlapping(readRoot, from, to) { part($0, from: id) } }
  }

  private func part(_ index: Int, from id: UInt64) {
    guard slots[index].id > id else {
      awaitedBy(index, -1)
      return
    }
    slots[index].blockers -= 1
    if slots[index].blockers == 0 && slots[index].state == .pending && !slots[index].replay {
      enterReady(index)
    }
  }

  /// A driver restart: every scheduled operation becomes a pending replay,
  /// in acceptance order.
  mutating func replayAll() {
    var at = oldest
    while at >= 0 {
      let lane = Int(slots[Int(at)].queue)
      slots[lane].laneActive = 0
      slots[lane].laneLow = 0
      slots[lane].laneBackground = 0
      for level in 0..<BlockQueue.readyLevels { setReadyRoot(lane, level, -1) }
      at = slots[Int(at)].after
    }
    firstReplay = -1
    lastReplay = -1
    at = oldest
    while at >= 0 {
      let index = Int(at)
      slots[index].state = .pending
      slots[index].replay = true
      slots[index].turn = BlockLinks()
      slots[index].turn.left = lastReplay
      if lastReplay >= 0 { slots[Int(lastReplay)].turn.right = at } else { firstReplay = at }
      lastReplay = at
      if slots[index].qos == .background { slots[Int(slots[index].queue)].laneBackground += 1 }
      at = slots[index].after
    }
  }

  /// Whether a later scheduled operation waits on this one, which has
  /// passed the barrier: a conflicting range, a flush accepted after it,
  /// or, for a flush, anything accepted after it.
  func awaited(_ index: Int) -> Bool {
    if slots[index].op == .flush { return Int(newest) != index }
    return slots[index].waiters > 0 || firstFlush >= 0
  }

  /// A flush waits for everything accepted before it and holds back
  /// everything accepted after it.
  func pastBarrier(_ index: Int) -> Bool {
    guard firstFlush >= 0 else { return true }
    if Int(firstFlush) == index { return Int(oldest) == index }
    return slots[index].id < slots[Int(firstFlush)].id
  }

  // MARK: Per-queue ready trees

  /// The six QoS classes, and Background work that later work waits on.
  static var readyLevels: Int { 7 }

  func readyRoot(_ lane: Int, _ level: Int) -> Int32 {
    switch level {
    case 0: slots[lane].ready0
    case 1: slots[lane].ready1
    case 2: slots[lane].ready2
    case 3: slots[lane].ready3
    case 4: slots[lane].ready4
    case 5: slots[lane].ready5
    default: slots[lane].ready6
    }
  }

  func setReadyRoot(_ lane: Int, _ level: Int, _ root: Int32) {
    switch level {
    case 0: slots[lane].ready0 = root
    case 1: slots[lane].ready1 = root
    case 2: slots[lane].ready2 = root
    case 3: slots[lane].ready3 = root
    case 4: slots[lane].ready4 = root
    case 5: slots[lane].ready5 = root
    default: slots[lane].ready6 = root
    }
  }

  // MARK: Trees

  private func links(_ node: Int32, _ set: BlockSet) -> BlockLinks {
    set == .span ? slots[Int(node)].span : slots[Int(node)].turn
  }

  private func put(_ node: Int32, _ set: BlockSet, _ value: BlockLinks) {
    if set == .span { slots[Int(node)].span = value } else { slots[Int(node)].turn = value }
  }

  private func ordered(_ first: Int32, _ second: Int32, _ set: BlockSet) -> Bool {
    if set == .span && slots[Int(first)].lba != slots[Int(second)].lba {
      return slots[Int(first)].lba < slots[Int(second)].lba
    }
    return slots[Int(first)].id < slots[Int(second)].id
  }

  private func weight(_ node: Int32) -> UInt64 {
    var value = slots[Int(node)].id &+ 0x9e37_79b9_7f4a_7c15
    value = (value ^ (value >> 30)) &* 0xbf58_476d_1ce4_e5b9
    value = (value ^ (value >> 27)) &* 0x94d0_49bb_1331_11eb
    return value ^ (value >> 31)
  }

  private func refresh(_ node: Int32) {
    var furthest = end(Int(node))
    let own = slots[Int(node)].span
    if own.left >= 0 { furthest = max(furthest, slots[Int(own.left)].reach) }
    if own.right >= 0 { furthest = max(furthest, slots[Int(own.right)].reach) }
    slots[Int(node)].reach = furthest
  }

  /// Rotate `node` above its parent.
  private func lift(_ node: Int32, _ set: BlockSet) {
    var own = links(node, set)
    let above = own.parent
    var parent = links(above, set)
    let top = parent.parent
    if parent.left == node {
      parent.left = own.right
      if own.right >= 0 {
        var moved = links(own.right, set)
        moved.parent = above
        put(own.right, set, moved)
      }
      own.right = above
    } else {
      parent.right = own.left
      if own.left >= 0 {
        var moved = links(own.left, set)
        moved.parent = above
        put(own.left, set, moved)
      }
      own.left = above
    }
    parent.parent = node
    own.parent = top
    put(above, set, parent)
    put(node, set, own)
    if top >= 0 {
      var grand = links(top, set)
      if grand.left == above { grand.left = node } else { grand.right = node }
      put(top, set, grand)
    }
    if set == .span {
      refresh(above)
      refresh(node)
    }
  }

  func insert(_ root: Int32, _ node: Int32, _ set: BlockSet) -> Int32 {
    put(node, set, BlockLinks())
    if set == .span { slots[Int(node)].reach = end(Int(node)) }
    guard root >= 0 else { return node }
    var at = root
    while true {
      var here = links(at, set)
      if set == .span {
        slots[Int(at)].reach = max(slots[Int(at)].reach, slots[Int(node)].reach)
      }
      if ordered(node, at, set) {
        if here.left >= 0 {
          at = here.left
          continue
        }
        here.left = node
      } else {
        if here.right >= 0 {
          at = here.right
          continue
        }
        here.right = node
      }
      put(at, set, here)
      break
    }
    var own = links(node, set)
    own.parent = at
    put(node, set, own)
    let mine = weight(node)
    var top = root
    while true {
      let above = links(node, set).parent
      if above < 0 {
        top = node
        break
      }
      if weight(above) >= mine { break }
      lift(node, set)
    }
    return top
  }

  func remove(_ root: Int32, _ node: Int32, _ set: BlockSet) -> Int32 {
    var top = root
    while true {
      let own = links(node, set)
      if own.left < 0 && own.right < 0 { break }
      let child: Int32
      if own.left < 0 {
        child = own.right
      } else if own.right < 0 {
        child = own.left
      } else {
        child = weight(own.left) > weight(own.right) ? own.left : own.right
      }
      lift(child, set)
      if links(child, set).parent < 0 { top = child }
    }
    let above = links(node, set).parent
    if above < 0 {
      top = -1
    } else {
      var parent = links(above, set)
      if parent.left == node { parent.left = -1 } else { parent.right = -1 }
      put(above, set, parent)
      if set == .span {
        var at = above
        while at >= 0 {
          refresh(at)
          at = slots[Int(at)].span.parent
        }
      }
    }
    put(node, set, BlockLinks())
    return top
  }

  /// The first node in key order, or -1.
  func first(_ root: Int32, _ set: BlockSet) -> Int32 {
    var at = root
    while at >= 0 {
      let left = links(at, set).left
      if left < 0 { break }
      at = left
    }
    return at
  }

  /// Visit every operation in a range tree whose blocks intersect
  /// `[from, to)`. Subtrees that end at or before `from`, and everything
  /// that starts at or after `to`, are skipped whole. `body` may change
  /// ready trees but not range trees.
  func overlapping(_ root: Int32, _ from: UInt64, _ to: UInt64, _ body: (Int) -> Void) {
    var at = root
    // 0: arrived from the parent; 1: left side finished; 2: node finished.
    var phase = 0
    while at >= 0 {
      let own = slots[Int(at)].span
      if phase == 0 {
        if slots[Int(at)].reach <= from {
          phase = 2
        } else if own.left >= 0 {
          at = own.left
        } else {
          phase = 1
        }
      } else if phase == 1 {
        if slots[Int(at)].lba < to {
          if end(Int(at)) > from { body(Int(at)) }
          if own.right >= 0 {
            at = own.right
            phase = 0
          } else {
            phase = 2
          }
        } else {
          phase = 2
        }
      } else {
        let above = own.parent
        if above >= 0 { phase = slots[Int(above)].span.left == at ? 1 : 2 }
        at = above
      }
    }
  }
}
