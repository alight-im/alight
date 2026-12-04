// Tarwin Appendix A.1, offset 200: the boot information block carries a
// `u64` of command options, "bits defined per train; only options the boot
// set's signature allows". Section 6.3: the boot configuration's kernel
// options are the bit numbers the kernel image's signature allows. The bits
// name the booted kernel image's own train — they travel inside the boot set
// with the kernel they configure, and at a soft reboot the new boot set's
// configuration is written for the new kernel — so the consuming kernel
// always decodes them with the assignment of its own train, and no cross
// train translation exists or is needed.
//
// This file is the kernel-side definition of the current train's assignment.
// The loader mirrors it exactly rather than importing this package: the image
// tools already sit above tarboot, so a tarboot dependency here would cycle
// the package graph. A bit not assigned by the train is not reserved for the
// caller to invent: it is zero in every valid handoff, because no signature
// of this train can allow an option the kernel has no meaning for.

/// One bit of the command-options word, by its bit number in the `u64`.
///
/// The assignments below are the train 26.11.1 assignment. Bits whose
/// effect exposes kernel internals are valid only on a debug image: the
/// security state's debug bit (Appendix A.1 offset 177 bit 1) must be set,
/// because a release image's signature never allows them and a handoff that
/// carries one anyway did not pass through a conforming tarboot.
public enum KernelCommandOptionBit: UInt8, Equatable, Sendable {
  /// Do not draw the boot splash on the framebuffer (section 6.6). Boot
  /// sets built for headless and manufacturing contexts carry this; the
  /// splash is decoration and nothing else keys on it.
  case suppressBootSplash = 0
  /// Do not draw the kernel's early console on a debug image's framebuffer.
  /// A debug boot that drives its console over a serial line carries this
  /// so the two consoles do not interleave. Meaningless without a debug
  /// image, where there is no early console; valid on any image because it
  /// only ever removes output.
  case suppressEarlyConsole = 1
  /// Keep the early console mapped and drawn after the boot stages hand the
  /// display to its driver. Debug images only: the console writes kernel
  /// text, including addresses, to the screen.
  case keepEarlyConsole = 2
  /// The kernel log records the bootstrap at full detail from the first
  /// stage. Debug images only: the detail names kernel addresses.
  case verboseBootstrapLog = 3
  /// Run the extended form of the kernel's startup self-checks (the heap
  /// check of the composition and the checks of the memory, scheduler and
  /// object stages), including the slow paths a production boot skips.
  /// Validation trains carry this; it weakens nothing because every check
  /// is a check the kernel already owes itself.
  case extendedStartupChecks = 4

  /// Whether the bit's effect exposes kernel internals and is therefore
  /// valid only when the handoff's security state carries the debug-image
  /// bit.
  public var debugOnly: Bool {
    switch self {
    case .suppressBootSplash, .suppressEarlyConsole, .extendedStartupChecks:
      return false
    case .keepEarlyConsole, .verboseBootstrapLog:
      return true
    }
  }
}

/// The number of bits train 26.11.1 assigns; bits at or above this
/// bit number are unassigned and must be zero.
public let kernelCommandOptionAssignedCount: UInt8 = 5

/// Mask of every assigned bit of the current train: the largest allowance
/// a signature of this train can grant. A bit outside the assignment can
/// never be allowed, because the kernel has no meaning for it.
public let kernelCommandOptionAssignmentMask: UInt64 =
  (UInt64(1) << kernelCommandOptionAssignedCount) - 1

/// Mask of the assigned bits that are valid only on a debug image.
public let kernelCommandOptionDebugOnlyMask: UInt64 =
  (UInt64(1) << KernelCommandOptionBit.keepEarlyConsole.rawValue)
  | (UInt64(1) << KernelCommandOptionBit.verboseBootstrapLog.rawValue)

/// The command-options word decoded into the kernel's consumption form.
/// Every property is the presence of one bit; nothing here allocates.
public struct KernelBootOptions: Equatable, Sendable {
  public var suppressBootSplash: Bool
  public var suppressEarlyConsole: Bool
  public var keepEarlyConsole: Bool
  public var verboseBootstrapLog: Bool
  public var extendedStartupChecks: Bool

  public init(
    suppressBootSplash: Bool, suppressEarlyConsole: Bool, keepEarlyConsole: Bool,
    verboseBootstrapLog: Bool, extendedStartupChecks: Bool
  ) {
    self.suppressBootSplash = suppressBootSplash
    self.suppressEarlyConsole = suppressEarlyConsole
    self.keepEarlyConsole = keepEarlyConsole
    self.verboseBootstrapLog = verboseBootstrapLog
    self.extendedStartupChecks = extendedStartupChecks
  }

  /// The options of a word with no bit set: the production default.
  public static var none: KernelBootOptions {
    KernelBootOptions(
      suppressBootSplash: false, suppressEarlyConsole: false, keepEarlyConsole: false,
      verboseBootstrapLog: false, extendedStartupChecks: false)
  }
}

/// Why one command-options word cannot be admitted.
public enum KernelCommandOptionRejection: UInt8, Equatable, Sendable, Error {
  /// A bit is set that the kernel's train does not assign; no signature of
  /// the train can have allowed it, so the word did not pass through a
  /// conforming tarboot or was altered after it did.
  case unassignedBit = 0
  /// A debug-only bit is set but the handoff's security state does not
  /// carry the debug-image bit.
  case debugBitOnNonDebugImage = 1
}

/// Decode the handoff's command-options word. `debugImage` is bit 1 of the
/// security state the same block carries. Returns the rejection when the
/// word is not one a conforming chain can produce for this kernel; the
/// kernel treats the handoff as invalid rather than masking the bit away,
/// because the bit arrived only through corruption of a filtered path.
public func decodeKernelBootOptions(
  _ word: UInt64, debugImage: Bool
) -> Result<KernelBootOptions, KernelCommandOptionRejection> {
  if word & ~kernelCommandOptionAssignmentMask != 0 {
    return .failure(.unassignedBit)
  }
  if !debugImage && word & kernelCommandOptionDebugOnlyMask != 0 {
    return .failure(.debugBitOnNonDebugImage)
  }
  func bit(_ option: KernelCommandOptionBit) -> Bool {
    word & (UInt64(1) << option.rawValue) != 0
  }
  return .success(
    KernelBootOptions(
      suppressBootSplash: bit(.suppressBootSplash),
      suppressEarlyConsole: bit(.suppressEarlyConsole),
      keepEarlyConsole: bit(.keepEarlyConsole),
      verboseBootstrapLog: bit(.verboseBootstrapLog),
      extendedStartupChecks: bit(.extendedStartupChecks)))
}

/// Encode options back into a word. The inverse of decoding, for producers
/// of this same train and for tests; never produces an unassigned bit. A soft
/// reboot to another train copies the next boot set's authenticated bitset
/// opaquely instead: assigning meanings to it with the running kernel's older
/// train would be cross-train translation.
public func encodeKernelBootOptions(_ options: KernelBootOptions) -> UInt64 {
  var word: UInt64 = 0
  if options.suppressBootSplash {
    word |= UInt64(1) << KernelCommandOptionBit.suppressBootSplash.rawValue
  }
  if options.suppressEarlyConsole {
    word |= UInt64(1) << KernelCommandOptionBit.suppressEarlyConsole.rawValue
  }
  if options.keepEarlyConsole {
    word |= UInt64(1) << KernelCommandOptionBit.keepEarlyConsole.rawValue
  }
  if options.verboseBootstrapLog {
    word |= UInt64(1) << KernelCommandOptionBit.verboseBootstrapLog.rawValue
  }
  if options.extendedStartupChecks {
    word |= UInt64(1) << KernelCommandOptionBit.extendedStartupChecks.rawValue
  }
  return word
}

/// Policy side of section 6.3: the allowance a kernel image signature
/// grants, as a mask over the same bit numbers. tarboot refuses a boot
/// configuration asking for a bit outside the allowance; the kernel-side
/// decode above is independent of the allowance because the filtered word
/// is what the block carries.
///
/// The allowance the signer grants for one image is part of the image's
/// signing policy and never exceeds the train's assignment mask. This helper
/// is the kernel-side check; tarboot mirrors the same rule because it cannot
/// import this package without cycling the boot/image package graph.
/// `requested` is admissible under `allowance` only when every requested bit
/// is allowed and every allowed bit is one the train assigns.
public func kernelCommandOptionsAdmissible(requested: UInt64, allowance: UInt64) -> Bool {
  requested & ~allowance == 0 && allowance & ~kernelCommandOptionAssignmentMask == 0
}
