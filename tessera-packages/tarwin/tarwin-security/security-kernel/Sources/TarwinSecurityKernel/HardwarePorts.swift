import KCore
import TarwinSecurity

// The two ways an architecture's hardware opens protected pages for one
// write (Tarwin.md section 25.2.1), as `ProtectedMemoryPort`s:
//
// - `AliasProtectedMemoryPort`: the pages have one read-only mapping, and
//   each CPU owns one last-level translation entry at an address of its
//   own. Opening stores a writable entry for the target frame there;
//   closing stores an empty entry and removes the translation the CPU
//   cached. Every architecture can do this.
// - `KeyedProtectedMemoryPort`: the pages are mapped once, under a
//   protection key or permission overlay that refuses writes. Opening
//   lifts the refusal in the calling CPU's own register and closing puts it
//   back; no translation changes.
//
// Both keep, per CPU, which page is open, and store only into that page.
// What the hardware is asked to do is in the two protocols below; the
// conformances over real instructions are in `tarwin-security/ports`.

/// The CPUs of the machine as a port sees them.
public protocol ProtectedPortProcessor {
  associatedtype InterruptState
  /// CPUs that can run kernel code on this machine. Never changes.
  var cpuCount: Int { get }
  /// The CPU the caller runs on, below `cpuCount`; nil when it runs on none.
  func currentCPU() -> Int?
  func maskInterrupts() -> InterruptState
  func restoreInterrupts(_ state: InterruptState)
  /// One turn of a spin wait.
  func spinPause()
}

/// Translation hardware for per-CPU writable aliases.
public protocol ProtectedAliasHardware: ProtectedPortProcessor {
  /// The last-level entry that maps the page frame at `physical` for kernel
  /// writes: not executable and not reachable from user mode.
  func writableLeaf(physical: UInt64) -> UInt64
  /// The calling CPU has stored a valid entry for `address`; make its next
  /// access use it. False when that cannot be guaranteed.
  func aliasPublished(address: UInt) -> Bool
  /// The calling CPU has stored an empty entry for `address`; remove every
  /// translation of it this CPU cached. False when one may remain.
  func aliasWithdrawn(address: UInt) -> Bool
}

/// A CPU's alias: kernel memory the caller keeps pinned, one per CPU. None
/// of it is authority: the entry and the address are fixed when the kernel
/// starts, and a store through the alias reaches only the frame the entry
/// names.
public struct ProtectedAliasSlot {
  /// The last-level translation entry for `address`, in a table the gate
  /// alone uses. It holds zero whenever the alias is closed.
  let entry: UnsafeMutablePointer<UInt64>
  /// The page-aligned address the entry translates. No other CPU's alias
  /// and nothing else is mapped there.
  let address: UInt
  /// One more than the open page of the run; zero when closed, and -1 when
  /// a failed open or close leaves the mechanism in uncertain state.
  var open: Int

  public init(entry: UnsafeMutablePointer<UInt64>, address: UInt) {
    self.entry = entry
    self.address = address
    open = 0
  }
}

@inline(__always)
private func protectedPortRegionsDisjoint(
  _ firstBase: UnsafeRawPointer?, _ firstCount: Int,
  _ secondBase: UnsafeRawPointer?, _ secondCount: Int
) -> Bool {
  memoryRegionsDisjoint(firstBase, firstCount, secondBase, secondCount)
}

public struct AliasProtectedMemoryPort<Hardware: ProtectedAliasHardware>: ProtectedMemoryPort {
  public let hardware: Hardware
  public let pageWordCount: Int
  public let wordCount: Int
  /// The run through its read-only mapping.
  private let words: UnsafePointer<UInt64>
  /// The physical address of each page of the run.
  private let frames: UnsafeBufferPointer<UInt64>
  private let slots: UnsafeMutableBufferPointer<ProtectedAliasSlot>

  /// A port over `frames.count` pages mapped read-only from `words`.
  /// `slots` holds one closed alias per CPU of `hardware`. Frame numbers and
  /// alias virtual addresses must each be distinct: duplicated backing would
  /// make two protected words share evidence, and a shared alias address
  /// would make two CPUs' opening mechanisms interfere. Frame metadata,
  /// slot metadata, entry memory and the protected run must also be
  /// pairwise disjoint because alias-entry stores are mutable mechanism
  /// evidence. Nil when there are no pages, a page holds no word, the run
  /// or an alias address is not page-aligned, a frame address is not
  /// page-aligned or is duplicated, an alias entry is not empty or overlaps
  /// another control region, alias addresses are duplicated, or `slots` is
  /// not one per CPU.
  public init?(
    hardware: Hardware, words: UnsafePointer<UInt64>, pageWordCount: Int,
    frames: UnsafeBufferPointer<UInt64>, slots: UnsafeMutableBufferPointer<ProtectedAliasSlot>
  ) {
    let pageBytes = pageWordCount.multipliedReportingOverflow(by: 8)
    guard pageWordCount > 0, !pageBytes.overflow, !frames.isEmpty, hardware.cpuCount > 0,
      slots.count == hardware.cpuCount, UInt(bitPattern: words) % UInt(pageBytes.partialValue) == 0
    else { return nil }
    let total = frames.count.multipliedReportingOverflow(by: pageWordCount)
    let totalBytes = total.partialValue.multipliedReportingOverflow(by: 8)
    guard !total.overflow, !totalBytes.overflow else { return nil }
    let frameBytes = UnsafeRawBufferPointer(frames)
    let slotBytes = UnsafeMutableRawBufferPointer(slots)
    guard protectedPortRegionsDisjoint(
      frameBytes.baseAddress, frameBytes.count,
      UnsafeRawPointer(slotBytes.baseAddress), slotBytes.count),
      protectedPortRegionsDisjoint(
        UnsafeRawPointer(words), totalBytes.partialValue,
        frameBytes.baseAddress, frameBytes.count),
      protectedPortRegionsDisjoint(
        UnsafeRawPointer(words), totalBytes.partialValue,
        UnsafeRawPointer(slotBytes.baseAddress), slotBytes.count)
    else { return nil }

    var frameIndex = 0
    while frameIndex < frames.count {
      let frame = frames[frameIndex]
      guard frame % UInt64(pageBytes.partialValue) == 0 else { return nil }
      var earlierFrame = 0
      while earlierFrame < frameIndex {
        guard frames[earlierFrame] != frame else { return nil }
        earlierFrame += 1
      }
      frameIndex += 1
    }

    var slotIndex = 0
    while slotIndex < slots.count {
      let slot = slots[slotIndex]
      guard slot.open == 0, slot.address % UInt(pageBytes.partialValue) == 0,
        protectedPortRegionsDisjoint(
          UnsafeRawPointer(slot.entry), MemoryLayout<UInt64>.stride,
          frameBytes.baseAddress, frameBytes.count),
        protectedPortRegionsDisjoint(
          UnsafeRawPointer(slot.entry), MemoryLayout<UInt64>.stride,
          UnsafeRawPointer(slotBytes.baseAddress), slotBytes.count),
        protectedPortRegionsDisjoint(
          UnsafeRawPointer(slot.entry), MemoryLayout<UInt64>.stride,
          UnsafeRawPointer(words), totalBytes.partialValue),
        slot.entry.pointee == 0
      else { return nil }
      var earlierSlot = 0
      while earlierSlot < slotIndex {
        let before = slots[earlierSlot]
        guard before.address != slot.address,
          protectedPortRegionsDisjoint(
            UnsafeRawPointer(before.entry), MemoryLayout<UInt64>.stride,
            UnsafeRawPointer(slot.entry), MemoryLayout<UInt64>.stride)
        else { return nil }
        earlierSlot += 1
      }
      slotIndex += 1
    }
    self.hardware = hardware
    self.words = words
    self.pageWordCount = pageWordCount
    self.frames = frames
    self.slots = slots
    wordCount = total.partialValue
  }

  public var cpuCount: Int { hardware.cpuCount }
  public var protectedRunBytes: UnsafeRawBufferPointer? {
    UnsafeRawBufferPointer(start: UnsafeRawPointer(words), count: wordCount * 8)
  }
  public func currentCPU() -> Int? { hardware.currentCPU() }
  public func maskInterrupts() -> Hardware.InterruptState { hardware.maskInterrupts() }
  public func restoreInterrupts(_ state: Hardware.InterruptState) {
    hardware.restoreInterrupts(state)
  }
  public func spinPause() { hardware.spinPause() }

  public func load(_ word: Int) -> UInt64 {
    guard word >= 0, word < wordCount else { return 0 }
    return words[word]
  }

  private func slot() -> UnsafeMutablePointer<ProtectedAliasSlot>? {
    guard let cpu = hardware.currentCPU(), cpu >= 0, cpu < slots.count,
      let base = slots.baseAddress
    else { return nil }
    return base + cpu
  }

  public func openAlias(forWord word: Int) -> Bool {
    guard word >= 0, word < wordCount, let slot = slot(), slot.pointee.open == 0,
      slot.pointee.entry.pointee == 0
    else { return false }
    let page = word / pageWordCount
    slot.pointee.entry.pointee = hardware.writableLeaf(physical: frames[page])
    guard hardware.aliasPublished(address: slot.pointee.address) else { return false }
    slot.pointee.open = page + 1
    return true
  }

  public func settleOpenFailure(forWord word: Int) -> Bool {
    guard word >= 0, word < wordCount, let slot = slot() else { return true }
    // A positive page belongs to an outer write whose open succeeded; the
    // failed nested open never changed it. A negative marker is itself the
    // uncertain state, so this failure did nothing to settle it.
    guard slot.pointee.open == 0 else { return slot.pointee.open > 0 }
    // If no valid entry remains, the failed open never reached translation
    // hardware in a way it has to withdraw.
    guard slot.pointee.entry.pointee != 0 else { return true }
    slot.pointee.entry.pointee = 0
    if hardware.aliasWithdrawn(address: slot.pointee.address) { return true }
    // The unknown translation must never become a usable writable alias by
    // accident: no positive open page means `store` can never pass for it,
    // while a later close can still retry the withdrawal.
    slot.pointee.open = -1
    return false
  }

  public func store(_ word: Int, _ value: UInt64) -> Bool {
    guard word >= 0, word < wordCount, let slot = slot(),
      slot.pointee.open == word / pageWordCount + 1,
      let alias = UnsafeMutablePointer<UInt64>(bitPattern: slot.pointee.address)
    else { return false }
    alias[word % pageWordCount] = value
    return true
  }

  /// False, with the alias still counted open, when the CPU's alias is not
  /// open or its cached translation could not be removed.
  public func closeAlias() -> Bool {
    guard let slot = slot(), slot.pointee.open != 0 else { return false }
    slot.pointee.entry.pointee = 0
    guard hardware.aliasWithdrawn(address: slot.pointee.address) else { return false }
    slot.pointee.open = 0
    return true
  }
}

/// A protection key or permission overlay that refuses kernel writes to the
/// protected pages until the calling CPU lifts it.
public protocol ProtectionKeyHardware: ProtectedPortProcessor {
  /// Let the calling CPU, and no other, write the protected pages. False
  /// when the port cannot prove writes are still refused; settling the
  /// failed open decides whether that uncertainty is fatal.
  func openWrites() -> Bool
  /// Refuse the calling CPU's writes to the protected pages again. False
  /// when they may still be allowed.
  func closeWrites() -> Bool
}

public struct KeyedProtectedMemoryPort<Hardware: ProtectionKeyHardware>: ProtectedMemoryPort {
  public let hardware: Hardware
  public let pageWordCount: Int
  public let wordCount: Int
  /// The run through its only mapping, which the key guards.
  private let words: UnsafeMutablePointer<UInt64>
  /// Per CPU, one more than the open page of the run; zero when closed,
  /// and -1 when a failed open or close leaves the key in uncertain state.
  private let open: UnsafeMutableBufferPointer<Int>

  /// A port over `pageCount` pages at `words`. `open` (uninitialized, one
  /// per CPU of `hardware`) is kernel memory the caller keeps pinned and
  /// must not overlap the protected run: initializing or updating the open
  /// page evidence may never write protected data. Nil, with the memory
  /// untouched, when there are no pages, a page holds no word, the run is
  /// not page-aligned, `open` is not one per CPU or it overlaps the run.
  public init?(
    hardware: Hardware, words: UnsafeMutablePointer<UInt64>, pageWordCount: Int, pageCount: Int,
    open: UnsafeMutableBufferPointer<Int>
  ) {
    let pageBytes = pageWordCount.multipliedReportingOverflow(by: 8)
    let total = pageCount.multipliedReportingOverflow(by: pageWordCount)
    let totalBytes = total.partialValue.multipliedReportingOverflow(by: 8)
    let openBytes = UnsafeMutableRawBufferPointer(open)
    guard pageWordCount > 0, pageCount > 0, !pageBytes.overflow, !total.overflow,
      !totalBytes.overflow, hardware.cpuCount > 0, open.count == hardware.cpuCount,
      UInt(bitPattern: words) % UInt(pageBytes.partialValue) == 0,
      protectedPortRegionsDisjoint(
        UnsafeRawPointer(words), totalBytes.partialValue,
        UnsafeRawPointer(openBytes.baseAddress), openBytes.count)
    else { return nil }
    open.initialize(repeating: 0)
    self.hardware = hardware
    self.words = words
    self.pageWordCount = pageWordCount
    self.open = open
    wordCount = total.partialValue
  }

  public var cpuCount: Int { hardware.cpuCount }
  public var protectedRunBytes: UnsafeRawBufferPointer? {
    UnsafeRawBufferPointer(start: UnsafeRawPointer(words), count: wordCount * 8)
  }
  /// A key or overlay exists only after its machine-wide activation proof.
  public var requiresProtectionKeyAdmission: Bool { true }
  public func currentCPU() -> Int? { hardware.currentCPU() }
  public func maskInterrupts() -> Hardware.InterruptState { hardware.maskInterrupts() }
  public func restoreInterrupts(_ state: Hardware.InterruptState) {
    hardware.restoreInterrupts(state)
  }
  public func spinPause() { hardware.spinPause() }

  public func load(_ word: Int) -> UInt64 {
    guard word >= 0, word < wordCount else { return 0 }
    return words[word]
  }

  private func cpu() -> Int? {
    guard let cpu = hardware.currentCPU(), cpu >= 0, cpu < open.count else { return nil }
    return cpu
  }

  public func openAlias(forWord word: Int) -> Bool {
    guard word >= 0, word < wordCount, let cpu = cpu(), open[cpu] == 0 else { return false }
    guard hardware.openWrites() else { return false }
    open[cpu] = word / pageWordCount + 1
    return true
  }

  public func settleOpenFailure(forWord word: Int) -> Bool {
    guard word >= 0, word < wordCount, let cpu = cpu() else { return true }
    // As in the alias port, a positive page belongs to an outer write and
    // must not be closed here; a negative marker is still uncertain.
    guard open[cpu] == 0 else { return open[cpu] > 0 }
    if hardware.closeWrites() { return true }
    open[cpu] = -1
    return false
  }

  public func store(_ word: Int, _ value: UInt64) -> Bool {
    guard word >= 0, word < wordCount, let cpu = cpu(), open[cpu] == word / pageWordCount + 1
    else { return false }
    words[word] = value
    return true
  }

  public func closeAlias() -> Bool {
    guard let cpu = cpu(), open[cpu] != 0, hardware.closeWrites() else { return false }
    open[cpu] = 0
    return true
  }
}
