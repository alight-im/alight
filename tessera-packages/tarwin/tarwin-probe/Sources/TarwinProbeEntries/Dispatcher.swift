import TarwinProbe

// The dispatcher of native probe hits (§27.2, PR-046): what stands between a
// hook point's `enter` and a pinned image. A kernel has one, built at boot;
// its architecture port forwards three things to it: the observer's
// `enterProbe`, `tarwin_probe_current_frame`, and a kernel-mode trap before
// it is treated as fatal.

/// A pinned probe image as the dispatcher enters it. The attach path builds
/// one in pinned kernel memory beside the image it verified and gives its
/// address as the attachment's image word (`ProbeDispatcher.image`); it
/// stays in place until the attachment's last hit has drained.
public struct ProbeLoadedImage {
  /// The entry veneer's address.
  public let entry: UInt64
  /// The executable text, `[textBase, textBase + textBytes)`.
  public let textBase: UInt64
  public let textBytes: UInt64
  /// The hook family the signed manifest names.
  public let hook: ProbeHook
  /// The attachment's pinned maps in manifest order.
  public let maps: UnsafeBufferPointer<ProbeMapBinding>

  /// Nil when the entry lies outside the text, the text is empty or wraps,
  /// or there are more maps than a probe may bind.
  public init?(
    entry: UInt64, textBase: UInt64, textBytes: UInt64, hook: ProbeHook,
    maps: UnsafeBufferPointer<ProbeMapBinding>
  ) {
    guard textBytes != 0, textBytes <= UInt64.max - textBase, entry >= textBase,
      entry - textBase < textBytes, maps.count <= 64
    else { return nil }
    self.entry = entry
    self.textBase = textBase
    self.textBytes = textBytes
    self.hook = hook
    self.maps = maps
  }
}

/// Enters pinned images for the hook points and answers the two questions
/// the architecture port has while one runs. Storage is fixed at boot: two
/// pointer-sized slots per CPU. Nothing here is shared between CPUs, so a
/// hit takes no lock and its cost does not depend on how many probes are
/// attached.
///
/// Each CPU's slot names the image its current hit entered. A hit that
/// interrupts another on the same CPU saves the interrupted image and
/// restores it when it ends, as `ProbeHelperFrames` does with the frame, so
/// a trap is always judged against the image that was running.
public struct ProbeDispatcher: ~Copyable, @unchecked Sendable {
  public let frames: ProbeHelperFrames
  @usableFromInline let running: UnsafeMutablePointer<UnsafePointer<ProbeLoadedImage>?>
  /// Whether the kernel runs with a shadow stack (AArch64 GCS, RISC-V
  /// Zicfiss); x64's trampoline finds that out itself.
  public let shadowStack: Bool

  /// The exact CPU population with per-CPU helper-frame and running-image
  /// slots. Boot integration compares this with the probe policy before any
  /// hook can attach.
  @inlinable @inline(__always)
  public var cpus: UInt64 { frames.cpus }

  public static func storageBytes(cpus: UInt64) -> UInt64? {
    guard let frames = ProbeHelperFrames.storageBytes(cpus: cpus) else { return nil }
    return frames + cpus * UInt64(MemoryLayout<UnsafePointer<ProbeLoadedImage>?>.stride)
  }

  /// `storage` is pinned kernel memory of `storageBytes(cpus:)` bytes,
  /// pointer-aligned, that outlives every hook point.
  public init?(storage: UnsafeMutableRawBufferPointer, cpus: UInt64, shadowStack: Bool = false) {
    guard let frameBytes = ProbeHelperFrames.storageBytes(cpus: cpus),
      let bytes = Self.storageBytes(cpus: cpus), UInt64(storage.count) >= bytes,
      let frames = ProbeHelperFrames(
        storage: UnsafeMutableRawBufferPointer(rebasing: storage[0..<Int(frameBytes)]),
        cpus: cpus),
      let base = storage.baseAddress
    else { return nil }
    self.frames = frames
    running = (base + Int(frameBytes)).bindMemory(
      to: UnsafePointer<ProbeLoadedImage>?.self, capacity: Int(cpus))
    running.initialize(repeating: nil, count: Int(cpus))
    self.shadowStack = shadowStack
  }

  /// The image word that names `image` to a hook point: what the attach
  /// path's pin step returns and `enter` is later given. Never zero.
  @inlinable
  public static func image(_ image: UnsafePointer<ProbeLoadedImage>) -> UInt64 {
    UInt64(UInt(bitPattern: image))
  }

  /// One hit on `cpu` of the image `image` names, with the hook's context:
  /// the verdict word, or the failed word when the image trapped, a helper
  /// faulted, the context is another hook family's, or `cpu` has no slot.
  /// `packet` is the packet at a packet or endpoint filter.
  @inlinable
  public func enter(
    image: UInt64, cpu: UInt64, context: borrowing ProbeContext, packet: ProbePacket = .none
  ) -> UInt64 {
    guard cpu < frames.cpus, let address = UInt(exactly: image),
      let loaded = UnsafePointer<ProbeLoadedImage>(bitPattern: address),
      loaded.pointee.hook == context.hook,
      var frame = ProbeHelperFrame(
        hook: loaded.pointee.hook, cpu: cpu, maps: loaded.pointee.maps, packet: packet)
    else { return ProbeNativeVerdict.failed }
    let slot = running + Int(cpu)
    let interrupted = slot.pointee
    slot.pointee = loaded
    let word = context.withLanes { lanes in
      frames.run(
        &frame, entry: loaded.pointee.entry, context: UnsafeRawPointer(lanes.baseAddress),
        shadowStack: shadowStack)
    }
    slot.pointee = interrupted
    return word
  }

  /// Run one hook hit through this dispatcher. The hook point remains the
  /// authority on publication, drainage, the signed instruction bound and
  /// verdict acceptance; the dispatcher supplies only pinned-image entry.
  /// Centralizing this composition keeps observers from capturing a second
  /// image-entry closure that could diverge from trap recovery.
  @inlinable @inline(__always)
  public func hit(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, meter: () -> UInt64,
    packet: ProbePacket = .none,
    redirectEndpointValid: (UInt64) -> Bool = { _ in false }
  ) -> ProbeHitResult {
    point.pointee.hit(
      cpu: cpu, context: context, meter: meter,
      enter: { image, lanes in
        enter(image: image, cpu: cpu, context: lanes, packet: packet)
      },
      redirectEndpointValid: redirectEndpointValid)
  }

  /// What the port's `tarwin_probe_current_frame` returns on `cpu`.
  @inlinable @inline(__always)
  public func currentFrame(cpu: UInt64) -> UnsafeMutableRawPointer? {
    guard let frame = frames.current(cpu: cpu) else { return nil }
    return UnsafeMutableRawPointer(frame)
  }

  /// For the port's trap handler, before it treats a kernel-mode trap as
  /// fatal: nil when the trap at `programCounter` on `cpu` is not inside the
  /// image the CPU's current hit entered. Otherwise the handler resumes as
  /// `probeTrapResume` describes, and that hit alone ends as failed.
  public func trapResume(programCounter: UInt64, cpu: UInt64) -> ProbeTrapResume? {
    guard cpu < frames.cpus, let loaded = running[Int(cpu)],
      let state = frames.trapped(
        programCounter: programCounter, cpu: cpu, textBase: loaded.pointee.textBase,
        textBytes: loaded.pointee.textBytes)
    else { return nil }
    return ProbeTrapResume(state: state)
  }
}
