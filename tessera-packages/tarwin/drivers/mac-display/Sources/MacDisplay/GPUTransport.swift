import HostedMetalGPU

public typealias MacDisplayTimingHandler = @MainActor (MacDisplayTiming) -> Void
public typealias MacDisplayPresentationHandler = @MainActor (HostedPresentation, Bool) -> Void

/// Supplies the lowest generation a replacement output object may use. The
/// first mode published by that object is one greater than this value.
@MainActor
public protocol MacDisplayOutputGenerationSource: AnyObject {
  func requiredInitialGeneration(forOutput output: UInt64) -> UInt64
}

@MainActor
protocol MacDisplayOutputRegistry: AnyObject {
  func registerOutput(_ output: MacDisplayOutput)
}

/// Trusted in-process display transport binding `MacDisplayOutput` scanout to
/// `HostedMetalGPU`. The transport owns the output lifecycle in both directions:
/// host mode and removal notifications configure or invalidate the GPU output,
/// while completed GPU copies are offered only to the live output object with
/// the same identity. Presentation acknowledgements are forwarded exactly once;
/// duplicate or stale acknowledgements are rejected by the GPU and reported to
/// the optional presentation handler as unaccepted.
@MainActor
public final class MacDisplayGPUTransport: MacDisplayTransport, MacDisplayOutputGenerationSource,
  MacDisplayOutputRegistry
{
  private final class OutputReference {
    weak var value: MacDisplayOutput?

    init(_ value: MacDisplayOutput) { self.value = value }
  }

  public let gpu: HostedMetalGPU
  public let compositor: UInt64
  public var timingHandler: MacDisplayTimingHandler?
  public var presentationHandler: MacDisplayPresentationHandler?

  private var modes: [UInt64: HostedOutputMode] = [:]
  private var outputs: [UInt64: OutputReference] = [:]

  public init?(gpu: HostedMetalGPU, compositor: UInt64) {
    guard compositor != 0 else { return nil }
    self.gpu = gpu
    self.compositor = compositor
  }

  /// Create an output whose local generation counter starts at the GPU's
  /// authoritative value for this output identity. This is required when an
  /// output object is replaced: generation zero belongs only to a wholly new
  /// output identity, never to a reattached one.
  public func makeOutput(id: UInt64) -> MacDisplayOutput? {
    MacDisplayOutput(
      id: id, device: gpu.device, transport: self,
      initialGeneration: requiredInitialGeneration(forOutput: id))
  }

  public func requiredInitialGeneration(forOutput output: UInt64) -> UInt64 {
    gpu.requiredInitialGeneration(output: output)
  }

  public func mode(forOutput output: UInt64) -> HostedOutputMode? {
    modes[output]
  }

  public func modeChanged(_ mode: HostedOutputMode) {
    guard gpu.configure(mode, compositor: compositor) else { return }
    modes[mode.output] = mode
  }

  public func outputRemoved(_ output: UInt64, generation: UInt64) {
    guard gpu.removeOutput(output, generation: generation) else { return }
    modes.removeValue(forKey: output)
  }

  public func timing(_ update: MacDisplayTiming) {
    timingHandler?(update)
  }

  public func presentationFinished(_ result: HostedPresentation) {
    let accepted = gpu.finishPresentation(result)
    presentationHandler?(result, accepted)
  }

  /// Collect one finished copy and offer its frame to the registered live
  /// output. A frame whose output has vanished or refuses it is immediately
  /// discarded at the GPU so its backing, producer references and hit map do
  /// not remain retained forever. Producer and import receipts are returned
  /// whether or not scanout accepted the frame.
  @discardableResult
  public func offerCompletedFrame(output id: UInt64) -> HostedCompositionResult? {
    guard let result = gpu.collect(output: id) else { return nil }
    if let frame = result.frame {
      let reception = liveOutput(for: id)?.receiveForTransport(frame)
      if reception == nil || reception == .rejected {
        presentationFinished(.discarded(frame.id))
      }
    }
    return result
  }

  func registerOutput(_ output: MacDisplayOutput) {
    outputs[output.id] = OutputReference(output)
  }

  private func liveOutput(for id: UInt64) -> MacDisplayOutput? {
    guard let reference = outputs[id] else { return nil }
    if let output = reference.value { return output }
    outputs.removeValue(forKey: id)
    return nil
  }
}
