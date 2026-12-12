// The x64 machine's platform events (§24.4 "device and CPU hot-plug",
// VM-063): an I/O APIC and the registers of the ACPI generic event device.
//
// The kernel emulates the local APICs (§23.4); "everything else is
// emulated by the VMM", so the I/O APIC is tvmm's. It has no line of a
// legacy device. Its one user is the generic event device, whose interrupt
// tells the guest's ACPI interpreter to run the `_EVT` method of the
// machine's tables, which reads here what happened: a processor was added.
//
// Both windows are on the machine's lane, like every device model.

public final class TvmmX64Events {
  /// The I/O APIC's registers.
  public static var ioApic: GuestAperture { .init(base: 0xfec0_0000, length: 4096) }
  /// The event registers, named by an operation region of the DSDT.
  public static var registers: GuestAperture { .init(base: 0xfec0_1000, length: 4096) }
  /// The I/O APIC's identifier, above every processor's the machine can have.
  public static let ioApicIdentifier: UInt8 = 254
  public static let pinCount = 24
  /// The global system interrupt of the generic event device.
  public static let eventLine = 16
  /// The device number of this state in a snapshot.
  public static let snapshotDevice = 33

  /// Event status bits.
  public static let processorEvent: UInt32 = 1
  public static let pciEvent: UInt32 = 2

  /// Register offsets in `registers`, each a 32-bit word. The status word
  /// holds what happened until the guest writes the bits back. A
  /// processor's bit is bit `index % 32` of word `index / 32` of the
  /// present words and of the arrival words; an arrival bit is cleared by
  /// writing it. The 32 PCI slots have one word each after those arrays.
  /// Their present word is the machine's, their arrival and withdrawal words
  /// are write-one-to-clear, and a bit written to the eject-request word
  /// asks the machine to remove that slot.
  public static let statusOffset: UInt64 = 0
  public static let presentOffset: UInt64 = 0x40
  public static let arrivedOffset: UInt64 = 0x80
  public static let processorWords = 8
  public static let pciPresentOffset: UInt64 = 0xa0
  public static let pciArrivedOffset: UInt64 = 0xa4
  public static let pciWithdrawnOffset: UInt64 = 0xa8
  public static let pciEjectRequestOffset: UInt64 = 0xac

  public let processorLimit: Int
  private let deliver: (UInt64, UInt32) -> Bool

  // I/O APIC.
  private var selector: UInt8 = 0
  private var identifier: UInt8 = TvmmX64Events.ioApicIdentifier
  private var redirection = [UInt64](repeating: 1 << 16, count: TvmmX64Events.pinCount)
  /// Edges that arrived on a masked pin, delivered when it is unmasked.
  private var latched: UInt32 = 0

  // Event registers.
  private var status: UInt32 = 0
  private var present = [UInt32](repeating: 0, count: TvmmX64Events.processorWords)
  private var arrived = [UInt32](repeating: 0, count: TvmmX64Events.processorWords)
  private var pciPresent: UInt32 = 0
  private var pciArrived: UInt32 = 0
  private var pciWithdrawn: UInt32 = 0
  private var pciEjectRequests: UInt32 = 0

  /// `deliver` injects an interrupt message (address, data) into the
  /// machine; false when it could not, and the edge is kept.
  /// `initialPciSlots` is the bit mask of functions the machine already
  /// has. They are present without arrival events: they were there before
  /// the guest started.
  public init?(
    processorLimit: Int, bootProcessors: Int, initialPciSlots: UInt32 = 0,
    deliver: @escaping (UInt64, UInt32) -> Bool
  ) {
    guard bootProcessors >= 1, bootProcessors <= processorLimit,
      processorLimit <= TvmmX64Events.processorWords * 32,
      processorLimit <= Int(TvmmX64Events.ioApicIdentifier)
    else { return nil }
    self.processorLimit = processorLimit
    self.deliver = deliver
    pciPresent = initialPciSlots
    for index in 0..<bootProcessors { present[index >> 5] |= 1 << UInt32(index & 31) }
  }

  public func processorIsPresent(_ index: Int) -> Bool {
    index >= 0 && index < processorLimit && present[index >> 5] & (1 << UInt32(index & 31)) != 0
  }

  public var presentProcessors: Int { present.reduce(0) { $0 + $1.nonzeroBitCount } }

  /// Bit masks of the machine's 32 PCI slots. The runtime uses the present
  /// mask to prove that firmware visibility and bridge occupancy are the
  /// same fact before any vCPU runs.
  public var pciPresentMask: UInt32 { pciPresent }
  public var pciEjectRequestMask: UInt32 { pciEjectRequests }

  /// A function was installed in PCI slot `slot`. If its earlier withdrawal
  /// is still an unacknowledged event, installation and withdrawal cancel in
  /// the guest-visible log: the guest never saw the slot become empty.
  /// Otherwise this is an arrival. False only for a slot already present.
  public func addPci(slot: Int) -> Bool {
    guard (0..<32).contains(slot) else { return false }
    let bit = UInt32(1) << UInt32(slot)
    guard pciPresent & bit == 0 else { return false }
    pciPresent |= bit
    if pciWithdrawn & bit != 0 {
      pciWithdrawn &= ~bit
    } else {
      pciArrived |= bit
    }
    raise(TvmmX64Events.pciEvent)
    return true
  }

  /// The function of PCI slot `slot` was hidden from the guest. If its
  /// arrival is still unacknowledged the two transitions cancel; otherwise
  /// this is a withdrawal. The eject request itself remains until cleanup
  /// succeeds, so a quarantined removal can be retried. False only for a
  /// slot already absent.
  public func withdrawPci(slot: Int) -> Bool {
    guard (0..<32).contains(slot) else { return false }
    let bit = UInt32(1) << UInt32(slot)
    guard pciPresent & bit != 0 else { return false }
    pciPresent &= ~bit
    if pciArrived & bit != 0 {
      pciArrived &= ~bit
    } else {
      pciWithdrawn |= bit
    }
    raise(TvmmX64Events.pciEvent)
    return true
  }

  /// Clear an eject request that cannot refer to a live removal any more
  /// (the slot is already absent and not quarantined). Retained requests of
  /// quarantined removals are what make a later retry possible.
  public func clearPciEjectRequest(slot: Int) {
    guard (0..<32).contains(slot) else { return }
    pciEjectRequests &= ~(UInt32(1) << UInt32(slot))
  }

  /// A processor was added: the guest finds it present and is told to look.
  /// False when the machine has no such processor to add.
  public func addProcessor(_ index: Int) -> Bool {
    guard index >= 0, index < processorLimit, !processorIsPresent(index) else { return false }
    present[index >> 5] |= 1 << UInt32(index & 31)
    arrived[index >> 5] |= 1 << UInt32(index & 31)
    raise(TvmmX64Events.processorEvent)
    return true
  }

  private func raise(_ bits: UInt32) {
    status |= bits
    edge(pin: TvmmX64Events.eventLine)
  }

  // MARK: I/O APIC

  private func edge(pin: Int) {
    latched |= 1 << UInt32(pin)
    service()
  }

  /// Deliver every latched edge whose pin is not masked.
  private func service() {
    var pending = latched
    while pending != 0 {
      let pin = pending.trailingZeroBitCount
      pending &= pending - 1
      let entry = redirection[pin]
      guard entry & (1 << 16) == 0 else { continue }
      let vector = UInt32(entry & 0xff)
      let mode = UInt32(entry >> 8 & 7)
      let logical = entry & (1 << 11) != 0
      let destination = UInt64(entry >> 56)
      let address: UInt64 = 0xfee0_0000 | destination << 12 | (logical ? 4 : 0)
      // An edge, whatever the entry says of its trigger: the event device
      // has no level to hold.
      if deliver(address, vector | mode << 8) { latched &= ~(1 << UInt32(pin)) }
    }
  }

  private func ioApicRegister(_ index: UInt8) -> UInt32 {
    switch index {
    case 0: return UInt32(identifier) << 24
    case 1: return UInt32(TvmmX64Events.pinCount - 1) << 16 | 0x20
    case 2: return UInt32(identifier) << 24
    case 0x10..<UInt8(0x10 + 2 * TvmmX64Events.pinCount):
      let entry = redirection[Int(index - 0x10) / 2]
      return UInt32(truncatingIfNeeded: index & 1 == 0 ? entry : entry >> 32)
    default: return 0
    }
  }

  private func setIoApicRegister(_ index: UInt8, _ value: UInt32) {
    switch index {
    case 0: identifier = UInt8(value >> 24 & 0xff)
    case 0x10..<UInt8(0x10 + 2 * TvmmX64Events.pinCount):
      let pin = Int(index - 0x10) / 2
      // Delivery status and remote IRR are the controller's, not the guest's.
      if index & 1 == 0 {
        redirection[pin] =
          redirection[pin] & ~0xffff_ffff | UInt64(value & ~(UInt32(1) << 12 | 1 << 14))
      } else {
        redirection[pin] = redirection[pin] & 0xffff_ffff | UInt64(value) << 32
      }
      service()
    default: break
    }
  }

  // MARK: Guest access

  /// A read of `width` bytes at `offset` of `window`. Whole 32-bit words
  /// are what the registers are; anything else reads as zero.
  public func read(_ window: GuestAperture, offset: UInt64, width: Int) -> UInt64 {
    guard width == 4, offset % 4 == 0 else { return 0 }
    if window.base == TvmmX64Events.ioApic.base {
      switch offset {
      case 0x00: return UInt64(selector)
      case 0x10: return UInt64(ioApicRegister(selector))
      default: return 0
      }
    }
    let word = Int(offset / 4)
    let presentWord = Int(TvmmX64Events.presentOffset / 4)
    let arrivedWord = Int(TvmmX64Events.arrivedOffset / 4)
    switch word {
    case 0: return UInt64(status)
    case presentWord..<presentWord + TvmmX64Events.processorWords:
      return UInt64(present[word - presentWord])
    case arrivedWord..<arrivedWord + TvmmX64Events.processorWords:
      return UInt64(arrived[word - arrivedWord])
    case Int(TvmmX64Events.pciPresentOffset / 4): return UInt64(pciPresent)
    case Int(TvmmX64Events.pciArrivedOffset / 4): return UInt64(pciArrived)
    case Int(TvmmX64Events.pciWithdrawnOffset / 4): return UInt64(pciWithdrawn)
    case Int(TvmmX64Events.pciEjectRequestOffset / 4): return UInt64(pciEjectRequests)
    default: return 0
    }
  }

  /// A write of `width` bytes at `offset` of `window`; what is not a
  /// register, or not a whole word of one, is ignored.
  public func write(_ window: GuestAperture, offset: UInt64, width: Int, value: UInt64) {
    guard width == 4, offset % 4 == 0 else { return }
    let value = UInt32(truncatingIfNeeded: value)
    if window.base == TvmmX64Events.ioApic.base {
      switch offset {
      case 0x00: selector = UInt8(value & 0xff)
      case 0x10: setIoApicRegister(selector, value)
      default: break
      }
      return
    }
    let word = Int(offset / 4)
    let arrivedWord = Int(TvmmX64Events.arrivedOffset / 4)
    switch word {
    case 0:
      status &= ~value
      // What happened since the guest read the word is another event.
      if status != 0 { edge(pin: TvmmX64Events.eventLine) }
    case arrivedWord..<arrivedWord + TvmmX64Events.processorWords:
      arrived[word - arrivedWord] &= ~value
    case Int(TvmmX64Events.pciArrivedOffset / 4):
      pciArrived &= ~value
    case Int(TvmmX64Events.pciWithdrawnOffset / 4):
      pciWithdrawn &= ~value
    case Int(TvmmX64Events.pciEjectRequestOffset / 4):
      pciEjectRequests |= value
    default: break
    }
  }

  /// The window an access of `byteCount` bytes at `address` is in, if any.
  public static func window(address: UInt64, byteCount: UInt64) -> GuestAperture? {
    for window in [ioApic, registers] where containsSpan(window, address, byteCount) {
      return window
    }
    return nil
  }

  // MARK: Stopped state

  private static let stateRevision: UInt8 = 2

  /// The state a snapshot holds: revision, selector, identifier, the
  /// processor limit, the latched edges, the status word, the redirection
  /// table, the processor words and the four PCI slot words.
  public func stoppedState() -> [UInt8] {
    var out: [UInt8] = [TvmmX64Events.stateRevision, selector, identifier, 0]
    func put(_ value: UInt64, _ width: Int) {
      for byte in 0..<width { out.append(UInt8(truncatingIfNeeded: value >> (8 * byte))) }
    }
    put(UInt64(processorLimit), 4)
    put(UInt64(latched), 4)
    put(UInt64(status), 4)
    for entry in redirection { put(entry, 8) }
    for word in present { put(UInt64(word), 4) }
    for word in arrived { put(UInt64(word), 4) }
    put(UInt64(pciPresent), 4)
    put(UInt64(pciArrived), 4)
    put(UInt64(pciWithdrawn), 4)
    put(UInt64(pciEjectRequests), 4)
    return out
  }

  /// Take the state of a snapshot. It must be of a machine with this one's
  /// processor limit and `processors` processors present, the first ones;
  /// false, with nothing changed, otherwise.
  public func restoreStoppedState(_ state: [UInt8], processors: Int) -> Bool {
    let words = TvmmX64Events.processorWords
    guard state.count == 16 + 8 * TvmmX64Events.pinCount + 8 * words + 16,
      state[0] == TvmmX64Events.stateRevision, state[3] == 0
    else { return false }
    func word(_ at: Int, _ width: Int) -> UInt64 {
      (0..<width).reduce(UInt64(0)) { $0 | UInt64(state[at + $1]) << (8 * UInt64($1)) }
    }
    guard word(4, 4) == UInt64(processorLimit), word(8, 4) >> UInt64(TvmmX64Events.pinCount) == 0
    else { return false }
    var at = 16
    var table: [UInt64] = []
    for _ in 0..<TvmmX64Events.pinCount {
      table.append(word(at, 8))
      at += 8
    }
    var nowPresent: [UInt32] = []
    var nowArrived: [UInt32] = []
    for _ in 0..<words {
      nowPresent.append(UInt32(word(at, 4)))
      at += 4
    }
    for _ in 0..<words {
      nowArrived.append(UInt32(word(at, 4)))
      at += 4
    }
    let nowPciPresent = UInt32(word(at, 4))
    let nowPciArrived = UInt32(word(at + 4, 4))
    let nowPciWithdrawn = UInt32(word(at + 8, 4))
    let nowPciEjects = UInt32(word(at + 12, 4))
    guard processors >= 1, processors <= processorLimit,
      nowPciArrived & ~nowPciPresent == 0,
      nowPciArrived & nowPciWithdrawn == 0,
      nowPciWithdrawn & nowPciPresent == 0
    else { return false }
    for index in 0..<words * 32 {
      let bit = nowPresent[index >> 5] & (1 << UInt32(index & 31)) != 0
      guard bit == (index < processors) else { return false }
      if nowArrived[index >> 5] & (1 << UInt32(index & 31)) != 0, !bit { return false }
    }
    selector = state[1]
    identifier = state[2]
    latched = UInt32(word(8, 4))
    status = UInt32(word(12, 4))
    redirection = table
    present = nowPresent
    arrived = nowArrived
    pciPresent = nowPciPresent
    pciArrived = nowPciArrived
    pciWithdrawn = nowPciWithdrawn
    pciEjectRequests = nowPciEjects
    return true
  }
}
