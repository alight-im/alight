// Compiled for the kernel of this architecture, and hosted, where the
// tests run it against a model of the processor.
#if arch(x86_64) || !os(none)
import TarwinArchX64
import TarwinSched

/// The control and copies of x64's lazy unit, AMX, as the port uses them.
/// The kernel's conformer is `X64LazyTileRegisters`; the hosted tests
/// conform a model of the processor's rules. Every call is made with the
/// run queue's serialization held, on the CPU whose state it names.
public protocol X64LazyTileHardware {
  /// Arm or disarm the tile data's first-use trap (IA32_XFD) so that user
  /// code can execute exactly these units. False when the processor did
  /// not take the value.
  @_semantics("tarwin.context.any")
  mutating func publishUserAccess(_ access: X64UserVectorAccessMask) -> Bool
  /// XSAVE and XRSTOR of the tile configuration and tile data alone, in
  /// the standard format. A restore from an image whose header names
  /// neither component puts both in their initial state. Neither may run
  /// on live tile data while the trap is armed.
  @_semantics("tarwin.context.any")
  mutating func saveTiles(_ area: LazyVectorArea) -> Bool
  @_semantics("tarwin.context.any")
  mutating func restoreTiles(_ area: LazyVectorArea) -> Bool
}

/// x64's lazy unit under the scheduler's mask (section 12.10 rule 3).
///
/// One value per CPU. What it holds between calls:
///
/// - The tile data's first-use trap is armed exactly when the thread on
///   the CPU has no AMX in its mask.
/// - The tiles are in their initial state whenever that thread has no AMX,
///   and inside the kernel after a save. A first use therefore starts from
///   the initial state with nothing copied, the processor is not kept out
///   of its deeper idle states by tiles nobody owns, and arming the trap
///   never meets live tile data.
///
/// `initial` is one area per CPU, of a thread area's size and alignment,
/// which the port clears once: restoring from it is how tiles are put in
/// their initial state.
///
/// A copy the hardware refuses, or an area the storage no longer has, sets
/// `stateLost`, as on aarch64.
public struct X64LazyTiles<Hardware: X64LazyTileHardware, Storage: LazyVectorStorage>:
  LazyVectorPort
{
  public var hardware: Hardware
  public var storage: Storage
  public let layout: X64LazyAMXStorageLayout
  public let initial: LazyVectorArea
  public private(set) var stateLost = false
  private var published: UInt8?

  /// Nil when `initial` cannot hold an image of `layout`.
  // Invariant: `initial` is checked against the layout before it is
  // written, and the caller gives it to this CPU's port alone, pinned for
  // the port's life; only the 64-byte XSAVE header at byte 512 is read by
  // a restore that names no component, and the whole area is cleared.
  @_semantics("tarwin.context.any")
  public init?(
    hardware: Hardware, storage: Storage, layout: X64LazyAMXStorageLayout,
    initial: LazyVectorArea
  ) {
    guard layout.validStorage(address: initial.address, count: initial.count),
      let base = unsafe UnsafeMutableRawPointer(bitPattern: UInt(initial.address))
    else { return nil }
    var offset = 0
    while offset < Int(layout.storageBytes) {
      unsafe base.storeBytes(of: 0, toByteOffset: offset, as: UInt64.self)
      offset += 8
    }
    self.hardware = hardware
    self.storage = storage
    self.layout = layout
    self.initial = initial
  }

  /// The size of the area a thread needs for the unit, aligned to
  /// `X64LazyAMXStorageLayout.alignment`.
  @_semantics("tarwin.context.any")
  public var areaBytes: Int { Int(layout.storageBytes) }

  /// Something other than this port wrote the trap control: publish again
  /// at the next call.
  @_semantics("tarwin.context.any")
  public mutating func forgetPublishedAccess() { published = nil }

  @_semantics("tarwin.context.any")
  private mutating func publish(_ mask: UInt8) -> Bool {
    let unit = mask & ExtendedVectorUnit.amx.bit
    if published == unit { return true }
    guard hardware.publishUserAccess(unit != 0 ? .amx : X64UserVectorAccessMask()) else {
      published = nil
      return false
    }
    published = unit
    return true
  }

  @_semantics("tarwin.context.any")
  private mutating func area(_ thread: UInt64, firstUse: Bool = false) -> LazyVectorArea? {
    let found = firstUse
      ? storage.prepareArea(of: .amx, thread: thread)
      : storage.area(of: .amx, thread: thread)
    guard let area = found,
      layout.validStorage(address: area.address, count: area.count)
    else { return nil }
    return area
  }

  @_semantics("tarwin.context.any")
  public mutating func save(thread: UInt64, mask: UInt8) {
    guard mask & ExtendedVectorUnit.amx.bit != 0 else { return }
    // The thread is on the CPU, so the trap is disarmed already; this
    // publishes only after `forgetPublishedAccess`.
    if !publish(mask) { stateLost = true }
    if let area = area(thread) {
      if !hardware.saveTiles(area) { stateLost = true }
    } else {
      stateLost = true
    }
    // To the initial state while the trap is still disarmed.
    if !hardware.restoreTiles(initial) { stateLost = true }
  }

  @_semantics("tarwin.context.any")
  public mutating func restore(thread: UInt64, mask: UInt8) {
    guard publish(mask) else {
      stateLost = true
      return
    }
    guard mask & ExtendedVectorUnit.amx.bit != 0 else { return }
    guard let area = area(thread), hardware.restoreTiles(area) else {
      stateLost = true
      return
    }
  }

  /// Return the thread's pinned tile area to the composition-wide bank.
  /// The scheduler calls this only after the thread can never be saved into
  /// it again; migration deliberately does not take this path.
  @_semantics("tarwin.context.any")
  public mutating func release(thread: UInt64) {
    _ = storage.release(thread: thread)
  }

  @_semantics("tarwin.context.any")
  public mutating func enable(_ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8) -> Bool {
    guard unit == .amx, let area = area(thread, firstUse: true), clearHeader(area) else { return false }
    // The tiles are in their initial state by this type's rule; disarming
    // the trap is the whole of a first use. A control the processor refuses
    // leaves the lazy-state boundary unknown, exactly as it does on a switch.
    guard publish(mask) else {
      stateLost = true
      return false
    }
    return true
  }

  /// A save writes only its components' bits of the image's header, and a
  /// restore faults on a header with anything else in it, so the header of
  /// a thread's area is cleared before the area's first save.
  // Invariant: `area` passed `area(_:)`, so it is pinned kernel memory of
  // at least the layout's size (more than the 576 bytes written to) that
  // belongs to the thread on this CPU alone.
  @_semantics("tarwin.context.any")
  private func clearHeader(_ area: LazyVectorArea) -> Bool {
    guard let base = unsafe UnsafeMutableRawPointer(bitPattern: UInt(area.address))
    else { return false }
    var offset = 512
    while offset < 576 {
      unsafe base.storeBytes(of: 0, toByteOffset: offset, as: UInt64.self)
      offset += 8
    }
    return true
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The processor itself, through the architecture package's control and
  /// copies. The composition has proved AMX and the first-use trap for
  /// every CPU and enabled both tile components in XCR0.
  public struct X64LazyTileRegisters: X64LazyTileHardware {
    public let layout: X64LazyAMXStorageLayout

    @_semantics("tarwin.context.any")
    public init(layout: X64LazyAMXStorageLayout) { self.layout = layout }

    @_semantics("tarwin.context.any")
    public mutating func publishUserAccess(_ access: X64UserVectorAccessMask) -> Bool {
      x64PublishXFDUserAccess(access)
    }

    // Invariant: for both copies, the port passes only an area its storage
    // gave for the thread being switched, or its own per-CPU initial
    // image, checked against the layout, with the run queue's
    // serialization held on the CPU whose tiles are copied and the trap
    // disarmed.
    @_semantics("tarwin.context.any")
    public mutating func saveTiles(_ area: LazyVectorArea) -> Bool {
      unsafe saveX64LazyAMXState(storage: area.address, count: area.count, layout: layout)
    }

    // Invariant: as for `saveTiles`.
    @_semantics("tarwin.context.any")
    public mutating func restoreTiles(_ area: LazyVectorArea) -> Bool {
      unsafe restoreX64LazyAMXState(storage: area.address, count: area.count, layout: layout)
    }
  }
#endif
#endif
