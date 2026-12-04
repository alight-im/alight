import TarwinKMetal
import TvGpuGuest

/// The exact texture tokens of MosaicDisplay profile 1. Format and layout
/// values are the `tessera.tvgpu` family tokens KMetal texture objects carry;
/// profile 1's only copy source is an uncompressed linear BGRA8 two-dimensional
/// texture with one layer, one mip level and one sample.
public enum KMetalTvGpuTextureProfile {
  public static let bgra8Unorm: UInt32 = 1
  public static let linear: UInt32 = 1
}

/// The `tessera.tvgpu` family backend for presentation: MosaicDisplay
/// version 1 commands over the paravirtual GPU's user-mode queue pair
/// (Tarwin.md section 22). It encodes into private scratch, publishes to
/// the command ring, rings the granted doorbell only after publication, and
/// reads copied completion slots.
public struct KMetalTvGpuPresentation<Doorbell: TvGpuDoorbellHook & ~Copyable>:
  KMetalPresentationBackend, ~Copyable
{
  private var channel: TvGpuPresentationChannel
  private var doorbell: Doorbell
  public let width: UInt32
  public let height: UInt32

  public var sourceRequirement: KMetalTextureRequirement? {
    KMetalTextureRequirement(
      width: width, height: height, depth: 1, layers: 1, mipLevels: 1,
      sampleCount: 1, format: KMetalTvGpuTextureProfile.bgra8Unorm,
      layout: KMetalTvGpuTextureProfile.linear, compression: 0)
  }

  /// `grant` is the surface registration the driver returned for this
  /// context; `endpoint` is the guest end of the queue pair negotiated for
  /// the same client, context and epoch.
  public init?(
    grant: MosaicGrant, endpoint: consuming TvGpuGuestEndpoint,
    commandScratch: UnsafeMutableRawBufferPointer,
    receiptScratch: UnsafeMutableRawBufferPointer, doorbell: consuming Doorbell
  ) {
    guard
      let channel = TvGpuPresentationChannel(
        grant: grant, endpoint: endpoint, commandScratch: commandScratch,
        receiptScratch: receiptScratch)
    else { return nil }
    self.channel = channel
    self.doorbell = doorbell
    width = grant.width
    height = grant.height
  }

  public mutating func submit(
    process: UInt64, epoch: UInt64, now: UInt64, deadline: UInt64, source: KMetalBackendSource
  ) -> KMetalBackendSubmission {
    let operation: MetalSurfaceOp
    var binding: UInt64 = 0
    switch source {
    case .clear(let color): operation = .clear(color)
    case .binding(let image):
      operation = .blit(image)
      binding = image
    }
    guard !channel.isRetired else { return .fault }
    guard
      let command = channel.present(
        by: process, epoch: epoch, now: now, deadline: deadline, operation: operation,
        canRead: { $0 == binding }, doorbell: &doorbell)
    else { return channel.isRetired ? .fault : .full }
    return .accepted(serial: command.serial)
  }

  public mutating func poll() -> KMetalBackendEvent {
    switch channel.pollEvent() {
    case .empty: return .none
    case .rendered(let command): return .rendered(serial: command.serial)
    case .released(let command): return .released(serial: command.serial)
    case .failed(let command): return .failed(serial: command.serial)
    case .rejected: return .fault
    }
  }

  public mutating func revoke() { channel.revoke() }

  /// The doorbell hook, for a caller that owns platform state inside it.
  public mutating func withDoorbell<R>(_ body: (inout Doorbell) -> R) -> R { body(&doorbell) }
}
