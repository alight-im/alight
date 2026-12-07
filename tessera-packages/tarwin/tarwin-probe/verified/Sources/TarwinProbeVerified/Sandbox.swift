import TarwinProbe
import TarwinProbeEntries

// Sandboxed native probe execution composition (Tarwin §27.2 to §27.4). A
// signed probe's machine code is never trusted with kernel memory: its only
// input lanes are the typed context, its only state operations are the seven
// bounded helpers, and its only control output is the verdict word decoded by
// the hook point. The pieces below centralize the two things every kernel
// composition otherwise had to improvise: the read-only helper vector directly
// below canonical text, and the one per-boot dispatcher/trap boundary.

/// The writable page directly below a canonical probe text load, or nil when
/// the text does not begin exactly at a page boundary with one whole page
/// below it. In the canonical probe memory layout the ELF metadata page is
/// not part of the executed image: after authentication and before sealing,
/// the loader repurposes that page as the kernel-controlled helper vector.
/// The caller must own the whole image slot and must make the page read-only
/// before any hit can run.
@safe
public func probeHelperVectorPage(
  belowText text: UnsafeMutableRawBufferPointer
) -> UnsafeMutableRawBufferPointer? {
  guard let textBase = text.baseAddress else { return nil }
  let address = UInt(bitPattern: textBase)
  guard address % UInt(ProbeHelperVector.pageBytes) == 0,
    address >= UInt(ProbeHelperVector.pageBytes)
  else { return nil }
  return unsafe UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: address - UInt(ProbeHelperVector.pageBytes)),
    count: Int(ProbeHelperVector.pageBytes))
}

/// Fill the helper-vector page below canonical `text` with the entries of
/// the kernel's seven bounded helpers plus the installed stack-protector
/// guard and nonreturning failure entry. False leaves the page unsealed and
/// the image unattached. The verifier never signs these addresses: they are the
/// running kernel's own entries, so they must be written after signature
/// verification and before W^X sealing, never taken from image bytes.
@safe
public func installProbeHelperVector(
  belowText text: UnsafeMutableRawBufferPointer, stackGuard: UInt64, stackFailure: UInt64
) -> Bool {
  guard let page = probeHelperVectorPage(belowText: text) else { return false }
  return unsafe ProbeHelperVector.fill(
    page, stackGuard: stackGuard, stackFailure: stackFailure, entry: probeHelperEntryAddress)
}

/// Whether one helper-vector page is exactly the kernel-controlled vector:
/// one nonzero entry for every helper in slot order, the exact nonzero
/// stack-protector guard and failure values in `ProbeHelperVector.guardSlot`
/// and `failureSlot`, little-endian,
/// and zero in every later byte. The signed image never carries these addresses, so a
/// nonzero byte outside the slots or a wrong/zero slot is evidence of memory
/// corruption or incomplete installation, never a valid vector variation.
@safe
public func probeHelperVectorPageIsExact(
  _ page: UnsafeRawBufferPointer, stackGuard: UInt64, stackFailure: UInt64,
  entry: (ProbeHelper) -> UInt64
) -> Bool {
  guard UInt64(page.count) == ProbeHelperVector.pageBytes else { return false }
  var slot: UInt64 = 0
  while slot < ProbeHelperVector.slots {
    guard let helper = ProbeHelper(rawValue: slot) else { return false }
    let expected = entry(helper)
    guard expected != 0 else { return false }
    var byte: UInt64 = 0
    while byte < ProbeHelperVector.slotBytes {
      let index = Int(slot * ProbeHelperVector.slotBytes + byte)
      guard unsafe page[index] == UInt8((expected >> (byte * 8)) & 255) else { return false }
      byte += 1
    }
    slot += 1
  }
  func exact(_ slot: UInt64, _ expected: UInt64) -> Bool {
    guard expected != 0 else { return false }
    var byte: UInt64 = 0
    while byte < ProbeHelperVector.slotBytes {
      let index = Int(slot * ProbeHelperVector.slotBytes + byte)
      guard unsafe page[index] == UInt8((expected >> (byte * 8)) & 255) else { return false }
      byte += 1
    }
    return true
  }
  guard exact(ProbeHelperVector.guardSlot, stackGuard),
    exact(ProbeHelperVector.failureSlot, stackFailure)
  else { return false }
  var index = Int((ProbeHelperVector.failureSlot + 1) * ProbeHelperVector.slotBytes)
  while index < page.count {
    guard unsafe page[index] == 0 else { return false }
    index += 1
  }
  return true
}

/// Whether the vector directly below canonical `text` is exactly the vector
/// of this running kernel's helper entries. Loader compositions check this
/// after installation and before making the page read-only; false means the
/// image is not executable input and must not be sealed or published.
@safe
public func installedProbeHelperVectorIsExact(
  belowText text: UnsafeMutableRawBufferPointer, stackGuard: UInt64, stackFailure: UInt64
) -> Bool {
  guard let page = probeHelperVectorPage(belowText: text) else { return false }
  return probeHelperVectorPageIsExact(
    UnsafeRawBufferPointer(page), stackGuard: stackGuard, stackFailure: stackFailure,
    entry: probeHelperEntryAddress)
}

/// A convenience wrapper around native probe execution. Storage is fixed and
/// per-CPU; entering a hit takes no lock and its cost is independent of how
/// many probes are attached. `ProbeDispatcher` supplies exact trap recovery
/// and helper-frame nesting. Verified kernel composition wires that
/// dispatcher directly, because observation platforms expose
/// `UnsafePointer<ProbeDispatcher>`; this harness remains useful to hosted
/// tests and simple compositions that want one object forwarding the same
/// entry, hit, frame and trap operations without reimplementing them.
@safe
public struct ProbeExecutionHarness: ~Copyable, @unchecked Sendable {
  public let dispatcher: ProbeDispatcher
  public let cpus: UInt64

  /// `storage` is pinned kernel memory of at least
  /// `ProbeDispatcher.storageBytes(cpus:)`, pointer-aligned and immutable in
  /// composition after boot except by the dispatcher itself.
  public init?(storage: UnsafeMutableRawBufferPointer, cpus: UInt64, shadowStack: Bool = false) {
    guard let dispatcher = unsafe ProbeDispatcher(
      storage: storage, cpus: cpus, shadowStack: shadowStack)
    else { return nil }
    self.dispatcher = dispatcher
    self.cpus = cpus
  }

  /// Enter a pinned loaded image through the sandboxed dispatcher. A wrong
  /// hook family, unavailable CPU slot, helper fault or trap produces the
  /// failed native word rather than escaping as kernel state.
  @inlinable @inline(__always)
  public func enter(
    image: UInt64, cpu: UInt64, context: borrowing ProbeContext, packet: ProbePacket = .none
  ) -> UInt64 {
    dispatcher.enter(image: image, cpu: cpu, context: context, packet: packet)
  }

  /// Run one hook hit through a hook point and this sandbox. The hook point
  /// remains the authority on publication, drainage, the signed instruction
  /// bound and verdict acceptance; the harness supplies only image entry.
  @inlinable @inline(__always)
  public func hit(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, meter: () -> UInt64,
    packet: ProbePacket = .none,
    redirectEndpointValid: (UInt64) -> Bool = { _ in false }
  ) -> ProbeHitResult {
    unsafe dispatcher.hit(
      point: point, cpu: cpu, context: context, meter: meter, packet: packet,
      redirectEndpointValid: redirectEndpointValid)
  }

  /// What the architecture's `tarwin_probe_current_frame` answers on `cpu`.
  @inlinable @inline(__always)
  public func currentFrame(cpu: UInt64) -> UnsafeMutableRawPointer? {
    unsafe dispatcher.currentFrame(cpu: cpu)
  }

  /// The architecture trap handler's probe answer. A program counter outside
  /// the text of the image running on this CPU is not a probe trap and must
  /// continue down the kernel's fatal-fault path.
  public func trapResume(programCounter: UInt64, cpu: UInt64) -> ProbeTrapResume? {
    dispatcher.trapResume(programCounter: programCounter, cpu: cpu)
  }
}
