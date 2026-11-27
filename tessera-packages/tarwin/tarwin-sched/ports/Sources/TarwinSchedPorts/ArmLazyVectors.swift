// Compiled for the kernel of this architecture, and hosted, where the
// tests run it against a model of the processor.
#if arch(arm64) || !os(none)
import TarwinArchAarch64
import TarwinSched

/// The registers and copies of aarch64's lazy units, as the port uses
/// them. The kernel's conformer is `ArmLazyVectorRegisters`; the hosted
/// tests conform a model of the processor's rules. Every call is made with
/// the run queue's serialization held, on the CPU whose state it names.
public protocol ArmLazyVectorHardware {
  /// Let lower-level code execute exactly these units (ordinary floating
  /// point is always among them). Where the kernel's own level shares the
  /// control, as in the host regime, this is also what lets the copies
  /// below execute, so the port publishes before it copies.
  @_semantics("tarwin.context.any")
  mutating func publishUserAccess(_ access: ArmUserVectorAccessMask)
  /// Copy the live z0...z31, p0...p15 and FFR out to, or in from, an
  /// `ArmSVEStateLayout` image. Not in streaming mode.
  @_semantics("tarwin.context.any")
  mutating func saveSVE(_ area: LazyVectorArea) -> Bool
  @_semantics("tarwin.context.any")
  mutating func restoreSVE(_ area: LazyVectorArea) -> Bool
  /// SVCR: bit 0 is streaming mode, bit 1 is ZA.
  @_semantics("tarwin.context.any")
  mutating func statusControl() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func setStatusControl(_ value: ArmSMEStatusControl) -> Bool
  /// The streaming z and p registers (`ArmStreamingSVEStateLayout`), in
  /// streaming mode only.
  @_semantics("tarwin.context.any")
  mutating func saveStreaming(_ area: LazyVectorArea) -> Bool
  @_semantics("tarwin.context.any")
  mutating func restoreStreaming(_ area: LazyVectorArea) -> Bool
  /// ZA and ZT0 (`ArmSMEZAStateLayout`), while ZA is on only.
  @_semantics("tarwin.context.any")
  mutating func saveZA(_ area: LazyVectorArea) -> Bool
  @_semantics("tarwin.context.any")
  mutating func restoreZA(_ area: LazyVectorArea) -> Bool
  /// FPSR, which a change of streaming mode resets.
  @_semantics("tarwin.context.any")
  mutating func floatingPointStatus() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func setFloatingPointStatus(_ value: UInt64)
}

/// Which of aarch64's lazy units a machine has, and their vector lengths
/// as the kernel set them for every CPU. A length of zero is a machine
/// without the unit.
public struct ArmLazyVectorLengths: Equatable, Sendable {
  public let sveBytes: UInt64
  public let streamingBytes: UInt64

  /// Nil for a length the architecture does not have.
  @_semantics("tarwin.context.any")
  public init?(sveBytes: UInt64, streamingBytes: UInt64) {
    guard sveBytes == 0 || ArmSVEStateLayout.validVectorLengthBytes(sveBytes),
      streamingBytes == 0 || ArmSVEStateLayout.validVectorLengthBytes(streamingBytes)
    else { return nil }
    self.sveBytes = sveBytes
    self.streamingBytes = streamingBytes
  }

  /// The size and alignment of the area a thread needs for `unit`, or nil
  /// when the machine does not have the unit.
  @_semantics("tarwin.context.any")
  public func areaBytes(of unit: ExtendedVectorUnit) -> Int? {
    switch unit {
    case .sve:
      return sveBytes == 0 ? nil : ArmSVEStateLayout.size(vectorLengthBytes: sveBytes)
    case .sme:
      guard let za = matrixOffset,
        let matrix = ArmSMEZAStateLayout.size(vectorLengthBytes: streamingBytes)
      else { return nil }
      return za + matrix
    case .amx:
      return nil
    }
  }

  @_semantics("tarwin.context.any")
  public static var areaAlignment: Int { 16 }

  /// An SME area is the port's own: the thread's SVCR in the first word,
  /// the streaming z and p image at byte 16 and the ZA image after it. Both
  /// images are sized for the machine's streaming length, a multiple of
  /// sixteen bytes, so each starts aligned.
  @_semantics("tarwin.context.any")
  static var streamingOffset: Int { 16 }

  @_semantics("tarwin.context.any")
  var matrixOffset: Int? {
    guard streamingBytes != 0,
      let streaming = ArmStreamingSVEStateLayout.size(vectorLengthBytes: streamingBytes)
    else { return nil }
    return Self.streamingOffset + streaming
  }
}

/// aarch64's lazy units under the scheduler's mask (section 12.10 rule 3).
///
/// One value per CPU. What it holds between calls:
///
/// - User code can execute exactly the units of the mask the scheduler last
///   named for the thread on this CPU; a unit outside it traps.
/// - SVCR is zero whenever the thread on the CPU has no SME in its mask,
///   and inside the kernel after a save. So kernel vector code never runs
///   in streaming mode, and a thread's first use of SME starts with
///   streaming mode and ZA off, which is the state in which the unit holds
///   nothing. The composition brings a CPU up with SVCR zero.
/// - A thread in streaming mode has its z and p registers in the streaming
///   image and none in the SVE image: there is one set of registers, and
///   the mode says which image they are.
///
/// A copy the hardware refuses, or an area the storage no longer has, sets
/// `stateLost`: the scheduler's calls return nothing, and a thread whose
/// registers could not be kept must not be resumed as if they had been.
public struct ArmLazyVectors<Hardware: ArmLazyVectorHardware, Storage: LazyVectorStorage>:
  LazyVectorPort
{
  public var hardware: Hardware
  public var storage: Storage
  public let lengths: ArmLazyVectorLengths
  /// True once some thread's unit state could not be saved or restored.
  public private(set) var stateLost = false
  /// The scheduler mask whose access is published on this CPU, or nil
  /// while that is not known.
  private var published: UInt8?

  @_semantics("tarwin.context.any")
  public init(hardware: Hardware, storage: Storage, lengths: ArmLazyVectorLengths) {
    self.hardware = hardware
    self.storage = storage
    self.lengths = lengths
  }

  /// Something other than this port wrote the access control (the CPU came
  /// back from a state that loses it): publish again at the next call.
  @_semantics("tarwin.context.any")
  public mutating func forgetPublishedAccess() { published = nil }

  @_semantics("tarwin.context.any")
  private mutating func publish(_ mask: UInt8) {
    if published == mask { return }
    var access = ArmUserVectorAccessMask.ordinaryFloatingPoint
    if mask & ExtendedVectorUnit.sve.bit != 0 { access.insert(.sve) }
    if mask & ExtendedVectorUnit.sme.bit != 0 { access.insert(.sme) }
    hardware.publishUserAccess(access)
    published = mask
  }

  @_semantics("tarwin.context.any")
  private mutating func area(
    _ unit: ExtendedVectorUnit, _ thread: UInt64, firstUse: Bool = false
  ) -> LazyVectorArea? {
    guard let bytes = lengths.areaBytes(of: unit) else { return nil }
    let found = firstUse
      ? storage.prepareArea(of: unit, thread: thread)
      : storage.area(of: unit, thread: thread)
    guard let area = found,
      area.address != 0,
      area.address & UInt64(ArmLazyVectorLengths.areaAlignment - 1) == 0,
      area.count >= bytes
    else { return nil }
    return area
  }

  /// The two images inside an SME area.
  @_semantics("tarwin.context.any")
  private func images(_ area: LazyVectorArea) -> (streaming: LazyVectorArea, matrix: LazyVectorArea)? {
    guard let matrix = lengths.matrixOffset else { return nil }
    let streaming = ArmLazyVectorLengths.streamingOffset
    return (
      LazyVectorArea(address: area.address + UInt64(streaming), count: matrix - streaming),
      LazyVectorArea(address: area.address + UInt64(matrix), count: area.count - matrix)
    )
  }

  // Invariant: `area` passed `area(_:_:)`: it is at least sixteen bytes of
  // pinned kernel memory, aligned to sixteen, that belongs to the thread
  // whose state this CPU is switching under the run queue's serialization,
  // so nothing else reads or writes it.
  @_semantics("tarwin.context.any")
  private func savedStatus(_ area: LazyVectorArea) -> UInt64? {
    guard let words = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(area.address))
    else { return nil }
    return unsafe words.pointee
  }

  // Invariant: as for `savedStatus`.
  @_semantics("tarwin.context.any")
  private func keepStatus(_ status: UInt64, _ area: LazyVectorArea) {
    guard let words = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(area.address))
    else { return }
    unsafe words.pointee = status
    unsafe words.advanced(by: 1).pointee = 0
  }

  /// Clear, in a saved SVE image, everything the ordinary vector registers
  /// are not: the z registers above their low sixteen bytes, the
  /// predicates and FFR. False for an image of another length.
  // Invariant: `area` passed `area(_:_:)` for SVE, so it holds a whole
  // image of `lengths.sveBytes`; every offset written is below that
  // image's size, and the area is the switching thread's alone.
  @_semantics("tarwin.context.any")
  private func scrubAboveOrdinary(_ area: LazyVectorArea) -> Bool {
    let length = lengths.sveBytes
    guard let size = ArmSVEStateLayout.size(vectorLengthBytes: length), area.count >= size,
      let predicates = ArmSVEStateLayout.predicatesOffset(vectorLengthBytes: length),
      let base = unsafe UnsafeMutableRawPointer(bitPattern: UInt(area.address)),
      unsafe base.load(as: UInt64.self) == length
    else { return false }
    let bytes = Int(length)
    var register = 0
    while register < 32 {
      let start = ArmSVEStateLayout.z0Offset + register * bytes
      var offset = start + 16
      while offset < start + bytes {
        unsafe base.storeBytes(of: 0, toByteOffset: offset, as: UInt64.self)
        offset += 8
      }
      register += 1
    }
    // Predicates and FFR are a multiple of two bytes each (a length of
    // sixteen bytes gives two-byte predicates).
    var offset = predicates
    while offset < size {
      unsafe base.storeBytes(of: 0, toByteOffset: offset, as: UInt16.self)
      offset += 2
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func save(thread: UInt64, mask: UInt8) {
    // The thread is the one on the CPU, so its mask is published already;
    // this publishes only after `forgetPublishedAccess`.
    publish(mask)
    var streaming = false
    if mask & ExtendedVectorUnit.sme.bit != 0 {
      let status = hardware.statusControl() & ArmSMEStatusControl.architecturalMask.rawValue
      streaming = status & ArmSMEStatusControl.streamingMode.rawValue != 0
      if let area = area(.sme, thread), let images = images(area) {
        keepStatus(status, area)
        if status & ArmSMEStatusControl.za.rawValue != 0, !hardware.saveZA(images.matrix) {
          stateLost = true
        }
        if streaming, !hardware.saveStreaming(images.streaming) { stateLost = true }
      } else {
        stateLost = true
      }
      // Leave the mode and turn ZA off whatever happened above: what
      // runs next must not run in this thread's mode.
      if status != 0, !hardware.setStatusControl(ArmSMEStatusControl(rawValue: 0)) { stateLost = true }
    }
    if mask & ExtendedVectorUnit.sve.bit != 0, !streaming {
      guard let area = area(.sve, thread), hardware.saveSVE(area) else {
        stateLost = true
        return
      }
    }
  }

  @_semantics("tarwin.context.any")
  public mutating func restore(thread: UInt64, mask: UInt8) {
    publish(mask)
    var streaming = false
    if mask & ExtendedVectorUnit.sme.bit != 0 {
      guard let area = area(.sme, thread), let images = images(area),
        let status = savedStatus(area), let value = ArmSMEStatusControl.exactly(status)
      else {
        stateLost = true
        return
      }
      if status != 0 {
        streaming = value.contains(.streamingMode)
        // Entering streaming mode resets FPSR, which the ordinary restore
        // before this call has just made the thread's.
        let floatingPointStatus = hardware.floatingPointStatus()
        guard hardware.setStatusControl(value) else {
          stateLost = true
          return
        }
        hardware.setFloatingPointStatus(floatingPointStatus)
        // ZA before the streaming registers, as the copies require.
        if value.contains(.za), !hardware.restoreZA(images.matrix) { stateLost = true }
        if streaming, !hardware.restoreStreaming(images.streaming) { stateLost = true }
      }
    }
    if mask & ExtendedVectorUnit.sve.bit != 0, !streaming {
      guard let area = area(.sve, thread), hardware.restoreSVE(area) else {
        stateLost = true
        return
      }
    }
  }

  /// Return the thread's pinned slots to the composition-wide banks. The
  /// scheduler calls this only after the thread can never be saved into
  /// them again; migration deliberately does not take this path.
  @_semantics("tarwin.context.any")
  public mutating func release(thread: UInt64) {
    _ = storage.release(thread: thread)
  }

  @_semantics("tarwin.context.any")
  public mutating func enable(_ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8) -> Bool {
    let before = mask & ~unit.bit
    switch unit {
    case .amx:
      return false
    case .sve:
      guard let area = area(.sve, thread, firstUse: true) else { return false }
      if before & ExtendedVectorUnit.sme.bit != 0 {
        // In streaming mode the registers are the streaming ones and an
        // SVE trap is not a first use of anything.
        publish(before)
        if hardware.statusControl() & ArmSMEStatusControl.streamingMode.rawValue != 0 {
          return false
        }
      }
      publish(mask)
      // The thread's ordinary vector registers are live and are the low
      // part of the scalable ones; the rest still holds what the last
      // thread with the unit left. Take the registers out, clear what is
      // not this thread's, and put them back.
      guard hardware.saveSVE(area), scrubAboveOrdinary(area), hardware.restoreSVE(area) else {
        publish(before)
        stateLost = true
        return false
      }
      return true
    case .sme:
      guard let area = area(.sme, thread, firstUse: true), images(area) != nil else { return false }
      publish(mask)
      // SVCR is zero here by this type's rule, and with both bits clear
      // the unit holds no state: entering streaming mode and turning ZA on
      // each start from zeroes. Make it so rather than assume it.
      if hardware.statusControl() & ArmSMEStatusControl.architecturalMask.rawValue != 0,
        !hardware.setStatusControl(ArmSMEStatusControl(rawValue: 0))
      {
        publish(before)
        stateLost = true
        return false
      }
      keepStatus(0, area)
      return true
    }
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_sched_ports_fpsr_read")
  @_semantics("tarwin.context.any")
  private func readFloatingPointStatus() -> UInt64

  @_extern(c, "tarwin_sched_ports_fpsr_write")
  @_semantics("tarwin.context.any")
  private func writeFloatingPointStatus(_ value: UInt64)

  /// The processor itself, through the architecture package's controls and
  /// copies. The composition has proved, for every CPU, the units its
  /// `ArmLazyVectorLengths` names, and set their lengths.
  public struct ArmLazyVectorRegisters: ArmLazyVectorHardware {
    @_semantics("tarwin.context.any")
    public init() {}

    @_semantics("tarwin.context.any")
    public mutating func publishUserAccess(_ access: ArmUserVectorAccessMask) {
      let current = armReadUserCoprocessorAccessControl()
      let next = armCPACRValue(current: current, userAccess: access)
      if next != current { armWriteUserCoprocessorAccessControl(next) }
    }

    // Invariant: for this and the five copies below, the port passes only an
    // area its storage gave for the thread being switched, checked for
    // size and alignment, with the run queue's serialization held on the
    // CPU whose registers are copied, after publishing access to the unit.
    @_semantics("tarwin.context.any")
    public mutating func saveSVE(_ area: LazyVectorArea) -> Bool {
      unsafe saveArmSVEState(storage: area.address, count: area.count)
    }

    // Invariant: as for `saveSVE`.
    @_semantics("tarwin.context.any")
    public mutating func restoreSVE(_ area: LazyVectorArea) -> Bool {
      unsafe restoreArmSVEState(storage: area.address, count: area.count)
    }

    // Invariant: the port reads and writes SVCR only for a thread whose
    // published mask has SME, on a machine whose lengths name the unit.
    @_semantics("tarwin.context.any")
    public mutating func statusControl() -> UInt64 {
      unsafe armSMEReadStatusControlRaw()
    }

    // Invariant: as for `statusControl`.
    @_semantics("tarwin.context.any")
    public mutating func setStatusControl(_ value: ArmSMEStatusControl) -> Bool {
      unsafe armSMEWriteStatusControl(value)
    }

    // Invariant: as for `saveSVE`.
    @_semantics("tarwin.context.any")
    public mutating func saveStreaming(_ area: LazyVectorArea) -> Bool {
      unsafe saveArmStreamingSVEState(storage: area.address, count: area.count)
    }

    // Invariant: as for `saveSVE`.
    @_semantics("tarwin.context.any")
    public mutating func restoreStreaming(_ area: LazyVectorArea) -> Bool {
      unsafe restoreArmStreamingSVEState(storage: area.address, count: area.count)
    }

    // Invariant: as for `saveSVE`.
    @_semantics("tarwin.context.any")
    public mutating func saveZA(_ area: LazyVectorArea) -> Bool {
      unsafe saveArmSMEZAState(storage: area.address, count: area.count)
    }

    // Invariant: as for `saveSVE`.
    @_semantics("tarwin.context.any")
    public mutating func restoreZA(_ area: LazyVectorArea) -> Bool {
      unsafe restoreArmSMEZAState(storage: area.address, count: area.count)
    }

    @_semantics("tarwin.context.any")
    public mutating func floatingPointStatus() -> UInt64 { readFloatingPointStatus() }

    @_semantics("tarwin.context.any")
    public mutating func setFloatingPointStatus(_ value: UInt64) {
      writeFloatingPointStatus(value)
    }
  }
#endif
#endif
