import TarwinIPC

/// The endpoint operations ring turns have taken and that have not
/// completed (decision NET-079). Nothing in this file allocates: an
/// operation is one inline record in words the owner supplies, found by
/// its ticket through a keyed open-addressed index, and chained on the
/// port it was submitted through so the port's closing walks only its own
/// operations.

/// One ring-carried endpoint operation: the port it was submitted through,
/// the reservation the port knows it by, the call and its operands without
/// the trailing port and key (those are the ring's own and the record's),
/// and whether the worker has accepted it. `started` is the only mutable
/// fact: the operation's identity never changes while it is held.
struct EndpointRingEntry {
  let port: UInt64
  let operation: PortOperation
  let call: UInt64
  let key: UInt64
  let operand0: UInt64
  let operand1: UInt64
  let operand2: UInt64
  let operand3: UInt64
  let operand4: UInt64
  var started: Bool

  var operands: (UInt64, UInt64, UInt64, UInt64, UInt64) {
    (operand0, operand1, operand2, operand3, operand4)
  }
}

/// The outstanding ring-carried operations of one network worker. An
/// operation is named by its entry's number plus one; zero names none.
///
/// All state lives in words the owner supplies, sized by
/// `storageWords(capacity:)`. Both indexes are open-addressed, at most
/// half full and closed by backward-shift deletion, so a lookup probes a
/// short run whatever the table has held before. Neither key is chosen by
/// a peer: tickets are the worker's own monotonic numbers and ports are
/// kernel object identifiers, so the indexes mix rather than keyed-hash.
/// A full table refuses a new operation; the owner moves it into larger
/// storage with `move(into:)`, which keeps every name. Copies of this
/// value name the same storage.
///
/// Storage layout, in 64-bit words:
///   0 live count, 1 capacity, 2 first free entry, 3 unused,
///   4 index slot count (each index), 5 unused, 6 words per record,
///   7...11 unused,
///   then `capacity` link records of eight words:
///     0 previous operation of the same port (zero at the head; the next
///       free entry while free), 1 next operation of the same port (zero
///       at the tail), 2 one while the entry is held, zero while free,
///       3 ticket, 4 port, 5...7 unused,
///   then `capacity` records each holding one `EndpointRingEntry`,
///   then the ticket index (one word per slot, an entry's name or zero),
///   then the port index (one word per slot, the head entry's name or
///   zero).
struct EndpointRingTable {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 12
  private static let linkWords = 8

  /// The largest capacity one table can be formatted with.
  static var capacityLimit: Int { 1 << 24 }

  private static var recordWords: Int { (MemoryLayout<EndpointRingEntry>.stride + 7) / 8 }

  /// The smallest power of two that keeps `capacity` entries at most half
  /// full, and at least four.
  private static func slots(for capacity: Int) -> Int {
    let wanted = UInt64(max(capacity * 2, 4))
    return 1 << (64 - (wanted - 1).leadingZeroBitCount)
  }

  private static func recordsAt(_ capacity: Int) -> Int { header + capacity * linkWords }
  private static func ticketsAt(_ capacity: Int) -> Int {
    recordsAt(capacity) + capacity * recordWords
  }
  private static func portsAt(_ capacity: Int) -> Int {
    ticketsAt(capacity) + slots(for: capacity)
  }

  /// Words of storage a table of `capacity` operations needs; nil for a
  /// capacity outside 1...capacityLimit.
  static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit else { return nil }
    return portsAt(capacity) + slots(for: capacity)
  }

  /// Format `storage` as an empty table of `capacity` operations. Nil
  /// when the storage is shorter than `storageWords(capacity:)`.
  init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      MemoryLayout<EndpointRingEntry>.alignment <= MemoryLayout<UInt64>.alignment
    else { return nil }
    words = storage
    for i in 0..<needed { words[i] = 0 }
    words[1] = UInt64(capacity)
    words[4] = UInt64(Self.slots(for: capacity))
    words[6] = UInt64(Self.recordWords)
    threadFree(from: 0)
  }

  /// Use `storage` a table was formatted in. Nil when its header does not
  /// describe a table that fits the storage.
  init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] >= 1, storage[1] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[1])
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      storage[0] <= storage[1], storage[2] <= storage[1],
      storage[4] == UInt64(Self.slots(for: capacity)),
      storage[6] == UInt64(Self.recordWords),
      MemoryLayout<EndpointRingEntry>.alignment <= MemoryLayout<UInt64>.alignment
    else { return nil }
    words = storage
  }

  /// Put every entry from `first` on onto the free chain, lowest first,
  /// and make the first of them the head.
  private func threadFree(from first: Int) {
    for index in first..<capacity {
      let l = link(index + 1)
      words[l] = index + 1 < capacity ? UInt64(index + 2) : 0
      words[l + 1] = 0
      words[l + 2] = 0
    }
    words[2] = first < capacity ? UInt64(first + 1) : 0
  }

  var count: Int { Int(words[0]) }
  var capacity: Int { Int(words[1]) }
  private var slotCount: Int { Int(words[4]) }

  // Invariant for the accessors below: a name is 1...capacity, and both
  // initializers proved the storage holds `capacity` link records,
  // `capacity` operation records and two times `slotCount` index words
  // after the header.
  private func link(_ name: Int) -> Int { Self.header + (name - 1) * Self.linkWords }
  private func ticketWord(_ slot: Int) -> Int { Self.ticketsAt(capacity) + slot }
  private func portWord(_ slot: Int) -> Int { Self.portsAt(capacity) + slot }
  private func holds(_ name: Int) -> Bool {
    name >= 1 && name <= capacity && words[link(name) + 2] != 0
  }
  private func record(_ name: Int) -> UnsafeMutableRawPointer {
    // Invariant: the words are the owner's storage, so its base is not nil.
    UnsafeMutableRawPointer(words.baseAddress.unsafelyUnwrapped)
      + (Self.recordsAt(capacity) + (name - 1) * Self.recordWords) * 8
  }

  /// The operation `name` names; nil when it names none.
  func entry(_ name: Int) -> EndpointRingEntry? {
    holds(name) ? record(name).load(as: EndpointRingEntry.self) : nil
  }

  /// The ticket the operation `name` names was admitted under; nil when it
  /// names none.
  func ticket(of name: Int) -> UInt64? {
    holds(name) ? words[link(name) + 3] : nil
  }

  // MARK: Indexes

  /// Where a key starts its probe run. `salt` keeps the two indexes from
  /// sharing a run shape.
  private func home(_ key: UInt64, salt: UInt64) -> Int {
    var x = key &+ salt
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return Int((x ^ (x >> 31)) & UInt64(slotCount - 1))
  }

  private static let ticketSalt: UInt64 = 0x9e37_79b9_7f4a_7c15
  private static let portSalt: UInt64 = 0xc2b2_ae3d_27d4_eb4f

  private func ticketHome(of name: Int) -> Int {
    home(words[link(name) + 3], salt: Self.ticketSalt)
  }
  private func portHome(of name: Int) -> Int {
    home(words[link(name) + 4], salt: Self.portSalt)
  }

  /// The ticket-index slot naming the operation of `ticket`, or the empty
  /// one its probe run ends at. At most half full, so the probe ends.
  private func probeTicket(_ ticket: UInt64) -> (slot: Int, name: Int) {
    var slot = home(ticket, salt: Self.ticketSalt)
    while true {
      let name = Int(words[ticketWord(slot)])
      if name == 0 { return (slot, 0) }
      if words[link(name) + 3] == ticket { return (slot, name) }
      slot = (slot + 1) & (slotCount - 1)
    }
  }

  /// The port-index slot holding the head of `port`'s chain, or the empty
  /// one its probe run ends at.
  private func probePort(_ port: UInt64) -> (slot: Int, name: Int) {
    var slot = home(port, salt: Self.portSalt)
    while true {
      let name = Int(words[portWord(slot)])
      if name == 0 { return (slot, 0) }
      if words[link(name) + 4] == port { return (slot, name) }
      slot = (slot + 1) & (slotCount - 1)
    }
  }

  /// Close the gap `gap` in the index at `base` — `ticketWord` or
  /// `portWord` — whose keys are recovered through `homeOf`.
  private func closeGap(
    _ gap: Int, at base: (Int) -> Int, homeOf: (Int) -> Int
  ) {
    var gap = gap
    var slot = (gap + 1) & (slotCount - 1)
    while true {
      let other = Int(words[base(slot)])
      if other == 0 { break }
      let distance = (slot &- homeOf(other)) & (slotCount - 1)
      if distance >= ((slot &- gap) & (slotCount - 1)) {
        words[base(gap)] = UInt64(other)
        gap = slot
      }
      slot = (slot + 1) & (slotCount - 1)
    }
    words[base(gap)] = 0
  }

  // MARK: Lookup

  /// The operation held under `ticket`; nil when none is.
  func number(of ticket: UInt64) -> Int? {
    guard count > 0 else { return nil }
    let name = probeTicket(ticket).name
    return name == 0 ? nil : name
  }

  /// The head of `port`'s chain — its longest-outstanding operation still
  /// in the table is at the tail; nil when the port holds none.
  func firstOfPort(_ port: UInt64) -> Int? {
    guard count > 0 else { return nil }
    let name = probePort(port).name
    return name == 0 ? nil : name
  }

  /// The operation of `name`'s port admitted after it; nil when it is the
  /// newest of its port.
  func nextInPortChain(_ name: Int) -> Int? {
    guard holds(name), words[link(name) + 1] != 0 else { return nil }
    return Int(words[link(name) + 1])
  }

  /// Mark the operation `name` names started: the worker accepted it.
  /// False when it names none.
  @discardableResult
  func markStarted(_ name: Int) -> Bool {
    guard holds(name) else { return false }
    var entry = record(name).load(as: EndpointRingEntry.self)
    entry.started = true
    record(name).storeBytes(of: entry, as: EndpointRingEntry.self)
    return true
  }

  // MARK: Admission and retirement

  /// Admit an operation under `ticket`, which no held operation has. Its
  /// entry joins the head of its port's chain. Nil, changing nothing, when
  /// the table is full.
  func insert(_ entry: EndpointRingEntry, ticket: UInt64) -> Int? {
    precondition(number(of: ticket) == nil, "ring operation ticket used twice")
    guard words[2] != 0 else { return nil }
    let name = Int(words[2])
    let l = link(name)
    words[2] = words[l]
    record(name).storeBytes(of: entry, as: EndpointRingEntry.self)
    words[l + 2] = 1
    words[l + 3] = ticket
    words[l + 4] = entry.port
    words[0] += 1
    // The ticket index is at most half full (live count is below capacity
    // while a free entry exists), so the probe ends at an empty slot.
    let found = probeTicket(ticket)
    words[ticketWord(found.slot)] = UInt64(name)
    let port = probePort(entry.port)
    let head = port.name
    words[l] = 0
    words[l + 1] = UInt64(head)
    if head != 0 { words[link(head)] = UInt64(name) }
    words[portWord(port.slot)] = UInt64(name)
    return name
  }

  /// Retire the operation `name` names. Nil when it names none.
  func remove(_ name: Int) -> EndpointRingEntry? {
    guard holds(name) else { return nil }
    let entry = record(name).load(as: EndpointRingEntry.self)
    let l = link(name)
    // Leave the ticket index.
    closeGap(probeTicket(words[l + 3]).slot, at: ticketWord, homeOf: ticketHome(of:))
    // Unlink from the port chain; the chain's head is the port index's
    // value, and an emptied chain leaves the port index.
    let previous = Int(words[l]), next = Int(words[l + 1])
    if next != 0 { words[link(next)] = UInt64(previous) }
    if previous != 0 {
      words[link(previous) + 1] = UInt64(next)
    } else {
      let port = probePort(entry.port)
      if next != 0 {
        words[portWord(port.slot)] = UInt64(next)
      } else {
        closeGap(port.slot, at: portWord, homeOf: portHome(of:))
      }
    }
    words[l] = words[2]
    words[l + 1] = 0
    words[l + 2] = 0
    words[2] = UInt64(name)
    words[0] -= 1
    return entry
  }

  /// Move every operation into `other`, which must be empty, hold at least
  /// this table's capacity and not share its storage. Names and the port
  /// chains are kept. False, changing nothing, otherwise. This table is
  /// empty afterwards.
  func move(into other: EndpointRingTable) -> Bool {
    guard other.count == 0, other.capacity >= capacity,
      other.words.baseAddress != words.baseAddress
    else { return false }
    // Entries keep their numbers, so the links are copied as they are.
    for i in 0..<capacity * Self.linkWords {
      other.words[Self.header + i] = words[Self.header + i]
    }
    for i in 0..<capacity * Self.recordWords {
      other.words[Self.recordsAt(other.capacity) + i] = words[Self.recordsAt(capacity) + i]
    }
    other.words[0] = words[0]
    // The free entries: those this table had, then the ones `other` adds.
    other.threadFree(from: capacity)
    var free = other.words[2]
    var index = capacity
    while index > 0 {
      if words[link(index) + 2] == 0 {
        other.words[other.link(index)] = free
        free = UInt64(index)
      }
      index -= 1
    }
    other.words[2] = free
    // Rebuild both indexes: `other` is empty of names but for those placed
    // here, so every probe ends at an empty slot.
    for name in 1...capacity where words[link(name) + 2] != 0 {
      var slot = other.ticketHome(of: name)
      while other.words[other.ticketWord(slot)] != 0 { slot = (slot + 1) & (other.slotCount - 1) }
      other.words[other.ticketWord(slot)] = UInt64(name)
      if words[link(name)] == 0 {
        var portSlot = other.portHome(of: name)
        while other.words[other.portWord(portSlot)] != 0 {
          portSlot = (portSlot + 1) & (other.slotCount - 1)
        }
        other.words[other.portWord(portSlot)] = UInt64(name)
      }
    }
    removeAll()
    return true
  }

  /// Retire every operation.
  func removeAll() {
    threadFree(from: 0)
    for slot in 0..<slotCount {
      words[ticketWord(slot)] = 0
      words[portWord(slot)] = 0
    }
    words[0] = 0
  }
}
