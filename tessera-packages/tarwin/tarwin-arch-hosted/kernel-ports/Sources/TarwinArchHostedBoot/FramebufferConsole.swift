import TarwinArchHostedMachine
import TarwinBoot

// Tarwin.md sections 4.2 and 6.6 on the hosted machine: the firmware
// framebuffer described by the admitted handoff is the one early console
// surface of an authenticated debug image. tarwin-boot owns the handoff's
// debug-image authority and the console's glyph drawing; the hosted machine
// owns the display aperture. This port is only the architecture mapping edge
// between them. It does not redraw text, reinterpret the mode or relax the
// exact physical-aperture match: a mismatch means the machine contradicts
// its handoff and receives no writer.

/// The hosted machine's one early framebuffer console.
///
/// The value is noncopyable because it consumes tarwin-boot's noncopyable
/// console admission. It retains the hosted aperture mapping for the
/// console's lifetime, so the raw mapping `DebugConsole` writes through can
/// never outlive the memory or the machine's mapping-slot ownership. Destroy
/// the console before or at display-driver takeover; `takeDisplay` is the
/// machine evidence that the firmware mode is over, not a memory reclamation
/// operation.
public struct HostedFramebufferConsole: ~Copyable {
  private let aperture: HostedFramebufferPixelMapping
  private var console: DebugConsole

  /// Consume composition-issued debug-console authority and map exactly the
  /// physical aperture it names. Nil when the platform has no displayed
  /// framebuffer, every hosted device-mapping slot is occupied, or the
  /// platform framebuffer's physical base, dimensions, stride or format are
  /// not the admitted handoff's. In every nil case the admission has been
  /// consumed: tarwin-boot still has exactly one console-authority answer.
  @unsafe public init?(machine: HostedMachine, admission: consuming DebugConsoleAdmission) {
    let physicalBase = admission.physicalBase
    let displayMode = admission.mode
    guard let aperture = machine.mapFramebufferAperture(),
      aperture.physicalBase == physicalBase,
      aperture.mode.width == displayMode.width,
      aperture.mode.height == displayMode.height,
      aperture.mode.stride == displayMode.stride,
      aperture.mode.format.rawValue == displayMode.format,
      aperture.bytes.count == displayMode.byteCount,
      let console = DebugConsole(mapped: aperture.bytes, admission: admission)
    else { return nil }
    self.aperture = aperture
    self.console = console
  }

  /// Write logical console text with tarwin-boot's production renderer.
  /// False is the production console's bottom-of-display answer; the port
  /// neither scrolls nor writes outside the admitted aperture.
  @discardableResult
  public mutating func write(_ text: StaticString) -> Bool {
    console.write(text)
  }

  /// The architecture ordering barrier after pixel stores. Direct aperture
  /// stores are already memory in the hosted execution, while hardware may
  /// drain write-combining buffers early; this operation still performs the
  /// machine's barrier so callers keep the architecture sequence they use
  /// before display-driver handoff or cross-CPU observation.
  public func orderingBarrier() {
    aperture.orderingBarrier()
  }
}

/// Why opening the composition's framebuffer-console answer failed before a
/// writer existed.
public enum HostedFramebufferConsoleOpenFailure: Error, Equatable {
  /// Production handoff admission refused or was consumed in the wrong order.
  case admission(EarlyBootCompositionFailure)
  /// The admitted handoff positively described an aperture, but the hosted
  /// machine could not map exactly that aperture. This is machine/handoff
  /// contradiction or resource exhaustion, never a negative display answer.
  case describedApertureUnavailable
}

/// Run tarwin-boot's production debug-console admission and, when the
/// admitted handoff positively describes a usable aperture, open it on the
/// hosted machine. A success of nil is only tarwin-boot's legitimate negative
/// answer: a release image, no framebuffer, or a framebuffer too small for a
/// glyph cell. A positive admission whose exact physical aperture the machine
/// cannot supply is `.describedApertureUnavailable`.
@unsafe public func admitHostedFramebufferConsole(
  machine: HostedMachine,
  composition: inout EarlyBootComposition
) -> Result<HostedFramebufferConsole?, HostedFramebufferConsoleOpenFailure> {
  switch composition.admitDebugConsole() {
  case .failure(let failure):
    return .failure(.admission(failure))
  case .success(nil):
    return .success(nil)
  case .success(.some(let admission)):
    guard let console = HostedFramebufferConsole(machine: machine, admission: admission)
    else { return .failure(.describedApertureUnavailable) }
    return .success(console)
  }
}
