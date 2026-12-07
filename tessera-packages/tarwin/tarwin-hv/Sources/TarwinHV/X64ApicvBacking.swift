// §23.4 Intel APICv backing-page and posted-interrupt composition. The
// virtual-APIC page is hardware-owned while a vCPU is entered: posted
// interrupts can commit IRR bits there without a VM exit, APIC-register
// virtualization can complete ordinary register reads and writes there, and
// an APIC-write exit can report a write only after that write reached the
// page. The in-kernel local-APIC model remains the machine's routing,
// arbitration, startup and timer authority, so Tarwin publishes its state
// before entry and imports exactly the hardware-committed facts at an exit
// boundary. Hardware bytes never replace that authority wholesale.

/// The machine's mapping from vCPU index to the pinned physical pages Intel
/// APICv consumes. The virtual-APIC pages are page aligned and distinct.
/// Posted-interrupt descriptors are naturally aligned 64-byte objects,
/// distinct from each other and outside every virtual-APIC page. The
/// APIC-access page is separate pinned machine memory whose host physical
/// address the VMCS names; the machine's stage-two translation must map the
/// architectural local-APIC guest physical page to it. Storage is
/// machine-owned, pinned and non-guest memory; this map allocates nothing.
public struct X64ApicvBackingMap: @unchecked Sendable {
  private let pages: UnsafePointer<UInt64>
  private let descriptors: UnsafePointer<UInt64>
  public let apicAccessPage: UInt64
  public let count: Int

  @unsafe public init?(
    pages pageStorage: UnsafeBufferPointer<UInt64>,
    descriptors descriptorStorage: UnsafeBufferPointer<UInt64>,
    apicAccessPage: UInt64
  ) {
    guard pageStorage.count > 0, pageStorage.count <= X64ApicBus.cpuLimit,
      pageStorage.count == descriptorStorage.count,
      let pageBase = pageStorage.baseAddress,
      let descriptorBase = descriptorStorage.baseAddress
    else { return nil }

    var index = 0
    while index < pageStorage.count {
      let page = pageBase[index]
      let descriptor = descriptorBase[index]
      guard page != 0, page & 4095 == 0,
        descriptor != 0, descriptor & 63 == 0,
        apicAccessPage != 0, apicAccessPage & 4095 == 0,
        apicAccessPage >> 12 != page >> 12,
        apicAccessPage + 4095 < descriptor || apicAccessPage > descriptor + 63
      else { return nil }

      // The hardware descriptor is exactly 64 bytes; its bytes must not be
      // inside this or another CPU's virtual-APIC page.
      guard descriptor + 63 < page || descriptor > page + 4095 else { return nil }
      var earlier = 0
      while earlier < index {
        let oldPage = pageBase[earlier]
        let oldDescriptor = descriptorBase[earlier]
        guard oldPage != page, oldDescriptor != descriptor,
          descriptor + 63 < oldPage || descriptor > oldPage + 4095,
          oldDescriptor + 63 < page || oldDescriptor > page + 4095,
          apicAccessPage + 4095 < oldDescriptor || apicAccessPage > oldDescriptor + 63
        else { return nil }
        earlier += 1
      }
      index += 1
    }
    pages = pageBase
    descriptors = descriptorBase
    self.apicAccessPage = apicAccessPage
    count = pageStorage.count
  }

  public func page(_ cpu: Int) -> UInt64? {
    guard cpu >= 0, cpu < count else { return nil }
    return pages[cpu]
  }

  public func descriptor(_ cpu: Int) -> UInt64? {
    guard cpu >= 0, cpu < count else { return nil }
    return descriptors[cpu]
  }
}

/// One vCPU's Intel APICv placement. The notification vector is a real
/// external-interrupt vector, never a CPU exception or the zero vector.
public struct X64ApicvConfiguration: Equatable, Sendable {
  public let virtualApicPage: UInt64
  public let postedInterruptDescriptor: UInt64
  /// Host physical page backing the guest's architectural local-APIC page
  /// for access virtualization. This is not the virtual-APIC page: hardware
  /// compares the stage-two translation output against it to raise
  /// APIC-access exits, so the machine composition must also use it as the
  /// backing page for guest physical 0xfee0_0000.
  public let apicAccessPage: UInt64
  public let notificationVector: UInt16

  public init?(
    virtualApicPage: UInt64,
    postedInterruptDescriptor: UInt64,
    apicAccessPage: UInt64,
    notificationVector: UInt16
  ) {
    guard virtualApicPage != 0, virtualApicPage & 4095 == 0,
      postedInterruptDescriptor != 0, postedInterruptDescriptor & 63 == 0,
      apicAccessPage != 0, apicAccessPage & 4095 == 0,
      virtualApicPage >> 12 != apicAccessPage >> 12,
      postedInterruptDescriptor + 63 < apicAccessPage
        || postedInterruptDescriptor > apicAccessPage + 4095,
      notificationVector >= 16 && notificationVector <= 255
    else { return nil }
    self.virtualApicPage = virtualApicPage
    self.postedInterruptDescriptor = postedInterruptDescriptor
    self.apicAccessPage = apicAccessPage
    self.notificationVector = notificationVector
  }
}

/// Architectural encodings and fixed-cost transfers of a virtual-APIC page.
/// Machine-memory access is supplied by the processor boundary rather than
/// by a raw pointer because the page is pinned machine memory outside the
/// guest physical address space.
public enum X64ApicvBacking {
  public static let pageBytes: UInt64 = 4096
  public static let descriptorBytes: UInt64 = 64
  public static let taskPriorityOffset: UInt32 = 0x80
  public static let endOfInterruptOffset: UInt32 = 0xb0
  public static let interruptCommandLowOffset: UInt32 = 0x300
  public static let interruptCommandHighOffset: UInt32 = 0x310
  public static let interruptRequestBase: UInt32 = 0x200

  /// Read one aligned 32-bit APIC register. Short, wide or missing reads
  /// are backing corruption, not zero evidence.
  public static func read32(
    page: UInt64, offset: UInt32,
    _ read: (UInt64, Int) -> UInt64?
  ) -> UInt32? {
    guard page != 0, page & 4095 == 0, offset < 0x400, offset & 0xf == 0,
      let value = read(page + UInt64(offset), 4), value >> 32 == 0
    else { return nil }
    return UInt32(value)
  }

  /// Write one aligned 32-bit APIC register. A partial write never counts
  /// as publication.
  public static func write32(
    page: UInt64, offset: UInt32, value: UInt32,
    _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    guard page != 0, page & 4095 == 0, offset < 0x400, offset & 0xf == 0
    else { return false }
    return write(page + UInt64(offset), 4, UInt64(value))
  }

  private static func bitmapWordIndex(_ wordIndex: UInt32) -> (pair: Int, high: Bool) {
    (Int(wordIndex / 2), wordIndex & 1 != 0)
  }

  /// Import one interrupt bitmap hardware committed in the backing page.
  /// The APIC layout has one 32-bit word every sixteen bytes for eight
  /// words; word zero holds vectors 0...31.
  public static func bitmap(
    page: UInt64, base: UInt32,
    _ read: (UInt64, Int) -> UInt64?
  ) -> VectorSet? {
    var vectors = VectorSet()
    var wordIndex: UInt32 = 0
    while wordIndex < 8 {
      guard let word = read32(page: page, offset: base + wordIndex * 16, read)
      else { return nil }
      let location = bitmapWordIndex(wordIndex)
      if word != 0 {
        let shifted = UInt64(word) << (location.high ? 32 : 0)
        switch location.pair {
        case 0: vectors.a |= shifted
        case 1: vectors.b |= shifted
        case 2: vectors.c |= shifted
        default: vectors.d |= shifted
        }
      }
      wordIndex += 1
    }
    return vectors
  }

  /// Import the IRR bitmap hardware committed in the backing page.
  public static func interruptRequests(
    page: UInt64,
    _ read: (UInt64, Int) -> UInt64?
  ) -> VectorSet? {
    bitmap(page: page, base: interruptRequestBase, read)
  }

  /// Import the ISR bitmap hardware committed in the backing page.
  public static func interruptsInService(
    page: UInt64,
    _ read: (UInt64, Int) -> UInt64?
  ) -> VectorSet? {
    bitmap(page: page, base: 0x100, read)
  }

  /// Publish one architectural interrupt bitmap (IRR, ISR or TMR) in the
  /// sixteen-byte-strided virtual-APIC layout. Every word is written or the
  /// bitmap is not considered published; the caller treats any false result
  /// as machine-memory corruption and does not enter the guest.
  public static func publishBitmap(
    page: UInt64, base: UInt32, vectors: VectorSet,
    _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    // Spelled without an array: allocating scratch storage is forbidden in
    // the kernel profile for what is architecturally a fixed four-pair
    // bitmap transfer.
    var pair = 0
    while pair < 4 {
      let lanes: UInt64
      switch pair {
      case 0: lanes = vectors.a
      case 1: lanes = vectors.b
      case 2: lanes = vectors.c
      default: lanes = vectors.d
      }
      var half = 0
      while half < 2 {
        let wordIndex = UInt32(pair * 2 + half)
        let value = UInt32(truncatingIfNeeded: lanes >> UInt64(half * 32))
        guard write32(page: page, offset: base + wordIndex * 16, value: value, write)
        else { return false }
        half += 1
      }
      pair += 1
    }
    return true
  }

  /// Publish the software APIC state hardware may consume during one entry.
  /// Timer values are publication-only synchronization facts: the in-kernel
  /// timer remains the counter authority, while their register bytes make
  /// reads and write exits architecturally coherent at the boundary. EOI is
  /// write-only and the read-only processor-priority/arbitration registers
  /// are hardware derived, so neither is written here.
  public static func publish(
    state: X64ApicState, page: UInt64, apicIdentifier: UInt32,
    _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    func word(_ index: Int, at offset: UInt32) -> Bool {
      guard state.words[index] >> 32 == 0 else { return false }
      return write32(
        page: page, offset: offset, value: UInt32(state.words[index]), write)
    }

    // Fixed machine facts live in the backing page too: xAPIC-form APIC ID
    // and the model's APIC version with six LVT entries.
    guard write32(
      page: page, offset: 0x20, value: (apicIdentifier & 0xff) << 24, write),
      write32(page: page, offset: 0x30, value: 0x14 | 6 << 16, write),
      word(1, at: 0x80), word(2, at: 0xd0), word(3, at: 0xe0),
      word(4, at: 0xf0), word(5, at: 0x280),
      write32(
        page: page, offset: interruptCommandLowOffset,
        value: UInt32(truncatingIfNeeded: state.words[7]), write),
      write32(
        page: page, offset: interruptCommandHighOffset,
        value: UInt32(truncatingIfNeeded: state.words[7] >> 32), write),
      word(8, at: 0x320), word(9, at: 0x2f0), word(10, at: 0x330),
      word(11, at: 0x340), word(12, at: 0x350), word(13, at: 0x360),
      word(14, at: 0x370), word(15, at: 0x3e0), word(16, at: 0x380),
      word(17, at: 0x390)
    else { return false }

    func bitmap(_ firstWord: Int, base: UInt32) -> Bool {
      var vectors = VectorSet()
      vectors.a = state.words[firstWord]
      vectors.b = state.words[firstWord + 1]
      vectors.c = state.words[firstWord + 2]
      vectors.d = state.words[firstWord + 3]
      return publishBitmap(page: page, base: base, vectors: vectors, write)
    }
    return bitmap(20, base: 0x200) && bitmap(24, base: 0x100)
      && bitmap(28, base: 0x180)
  }

  /// The APIC-register-write offsets whose completed backing value Intel may
  /// report through an APIC-write VM exit. Read faults and accesses outside
  /// the architectural register page are not represented here; they take the
  /// APIC-access decode path or fail closed.
  public static func writableRegister(offset: UInt32) -> Bool {
    switch offset {
    case 0x80, 0xb0, 0xd0, 0xe0, 0xf0, 0x280, 0x2f0, 0x300, 0x310,
      0x320, 0x330, 0x340, 0x350, 0x360, 0x370, 0x380, 0x3e0:
      return true
    default:
      return false
    }
  }

  /// The complete architectural interrupt command visible in the backing
  /// page. In xAPIC layout the destination half is the top byte of the high
  /// register; in x2APIC form it is the whole 32-bit register.
  public static func interruptCommand(
    page: UInt64, wide: Bool,
    _ read: (UInt64, Int) -> UInt64?
  ) -> UInt64? {
    guard let low = read32(page: page, offset: interruptCommandLowOffset, read),
      let high = read32(page: page, offset: interruptCommandHighOffset, read)
    else { return nil }
    let destination = wide ? UInt64(high) << 32 : UInt64(high & 0xff00_0000) << 32
    return destination | UInt64(low)
  }
}
