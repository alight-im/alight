import TarwinSecurity

// The kernel-side consumption form of the boot-chain evidence in Appendix
// A.1. Tarboot establishes the slot, security byte and filtered command
// options before control transfer; this package validates their wire shape,
// but a kernel that had to redecode independent bits at every use would still
// be open to partial or inconsistent interpretation. `KernelBootPolicy` is
// the single decoded answer the boot stages consume.

/// Which boot image the chain transferred to the kernel.
///
/// Values are the wire values of Appendix A.1 offset 176. `a` and `b` are
/// the update-controlled system slots; `recovery` is independently verified
/// recovery evidence rather than an update slot.
public enum KernelBootedSlot: UInt8, Equatable, Sendable {
  case a = 0
  case b = 1
  case recovery = 2

  /// Decode one already byte-validated slot field. Any other value is not a
  /// revision-1 boot slot.
  public init?(wireValue: UInt8) {
    self.init(rawValue: wireValue)
  }

  /// Whether the boot is the independently verified recovery boot. Recovery
  /// changes which system services and destructive recovery operations are
  /// legitimate, so the kernel must never treat it as just another slot byte.
  public var isRecovery: Bool { self == .recovery }
}

/// The boot policy established by one admitted handoff.
///
/// This type deliberately separates chain evidence from kernel behavior:
/// `security` and `slot` are boot-chain facts, `options` is the authenticated
/// configuration word after closed train decoding, and the computed console
/// properties are the behavior §§4.2 and 6.6 give those facts. The early
/// console exists only on a debug image. Suppressing it means no console is
/// established, so a simultaneous keep request has nothing to retain; the two
/// bits are therefore coherent rather than a hidden conflict. Verbose logging
/// and extended checks remain independent evidence because their exact debug
/// and signature admission has already been proven.
public struct KernelBootPolicy: Equatable, Sendable {
  /// The boot image the chain selected.
  public let slot: KernelBootedSlot
  /// The validated security-state byte, using TarwinSecurity's one canonical
  /// representation shared with image trust and attestation.
  public let security: BootSecurityState
  /// The command options after train-closed decoding against that security
  /// state.
  public let options: KernelBootOptions

  /// Compose one policy only when its disclosure options are admissible for
  /// its security state. `KernelBootOptions` cannot represent an unassigned
  /// bit, but its keep-console and verbose-log properties can still describe
  /// disclosure on a non-debug image if construction is left open; refusing
  /// that pair here keeps the type itself evidence of a validated handoff.
  public init?(
    slot: KernelBootedSlot, security: BootSecurityState, options: KernelBootOptions
  ) {
    guard security.debugImage || (!options.keepEarlyConsole && !options.verboseBootstrapLog)
    else { return nil }
    self.slot = slot
    self.security = security
    self.options = options
  }

  /// Whether this handoff is the independently verified recovery boot.
  public var recoveryBoot: Bool { slot.isRecovery }

  /// Whether the handoff requests suppression of tarboot's decorative boot
  /// splash. The splash is drawn before kernel entry, so this is boot-chain
  /// evidence the handoff preserves rather than a kernel display operation.
  public var bootSplashSuppressed: Bool { options.suppressBootSplash }

  /// Whether the kernel establishes its early console at boot entry.
  ///
  /// §4.2 admits the early console only on debug images. Suppression removes
  /// even that debug-image output; a non-debug handoff can never manufacture
  /// the console because the closed command-option proof has already rejected
  /// the disclosure bits that would require the debug security state.
  public var earlyConsoleInitiallyPresent: Bool {
    security.debugImage && !options.suppressEarlyConsole
  }

  /// Whether the early console remains mapped and drawn after display
  /// ownership passes from the boot stages to the display driver.
  ///
  /// Keeping applies only to a console that was established. A handoff may
  /// carry both suppress and keep because suppression wins by causal order:
  /// no console exists for the later keep bit to preserve.
  public var earlyConsoleRetainedAfterDisplayHandoff: Bool {
    earlyConsoleInitiallyPresent && options.keepEarlyConsole
  }

  /// Whether bootstrap logging starts at full detail. The bit is valid only
  /// on a debug image; validation has already made a release-image occurrence
  /// impossible rather than something this property silently masks.
  public var verboseBootstrapLog: Bool { options.verboseBootstrapLog }

  /// Whether the kernel runs the extended startup self-check form.
  public var extendedStartupChecks: Bool { options.extendedStartupChecks }

  /// The exact startup self-check coverage owed under this policy. Exposing
  /// the plan here keeps compositions from independently rediscovering which
  /// domains the train's one extended-check bit expands; construction is
  /// fixed-size and allocation-free.
  public var startupSelfChecks: KernelStartupSelfCheckPlan {
    KernelStartupSelfCheckPlan(policy: self)
  }
}
