/// The VM-scoped host audio service consumed by the virtio-sound device.
///
/// A service is granted to exactly one machine and is called only on the
/// serialized machine lane. Every data-plane answer is atomic and
/// nonblocking: `.wait` means nothing changed ownership and the device keeps
/// the descriptor head, while completion means the complete message moved.
/// Stream lifecycle methods commit host state before the device-visible
/// stream state changes.
public protocol VirtioSoundService: AnyObject {
  /// Whether this machine presently holds its audio grant. Revocation makes
  /// lifecycle and data operations fail as I/O errors rather than fabricating
  /// silent audio.
  var soundIsGranted: Bool { get }

  /// Install the readiness callback for this machine. The service invokes it
  /// whenever input availability or output capacity may have changed after an
  /// answer of `.wait`. The callback may arrive from another thread, but never
  /// reentrantly from inside one of the service's data or lifecycle methods;
  /// the embedder is responsible for serializing the resulting device retry on
  /// the machine lane. Nil detaches the machine before teardown.
  func setSoundReadinessHandler(_ handler: (() -> Void)?)

  /// Apply one PCM lifecycle/parameter transition. False is definite failure
  /// before host-visible partial state.
  func soundTransition(
    stream: UInt64, operation: UInt64, bufferBytes: UInt64, periodBytes: UInt64,
    channels: UInt64
  ) -> Bool

  /// Consume the complete output frame message or consume none of it.
  func soundConsumeOutput(stream: UInt64, bytes: [UInt8]) -> SoundIoAnswer

  /// Produce input frames. A short byte count is valid only with `final`,
  /// which is the stream's explicit end-of-input exception.
  func soundProduceInput(stream: UInt64, count: Int) -> SoundInputAnswer
}

/// Adapter from the virtio-sound host surface to a grant-scoped audio
/// service. Queue memory, PCI interruption and guest-memory pinning stay in
/// machine composition; only PCM ownership moves across this boundary.
public final class VirtioSoundServiceHost: VirtioServiceHost, SoundHost {
  private let service: any VirtioSoundService

  /// `readiness` must be safe for the service to invoke asynchronously. In a
  /// hosted machine it normally enters the machine lane and resumes the three
  /// work queues; the event queue is deliberately excluded because this
  /// profile offers no event types.
  public init(
    ram: GuestAperture, memory: any PinnedQueueMemory,
    operations: VirtioServiceOperations, service: any VirtioSoundService,
    readiness: @escaping () -> Void
  ) {
    self.service = service
    super.init(ram: ram, memory: memory, operations: operations)
    service.setSoundReadinessHandler(readiness)
  }

  public var audioGranted: Bool { service.soundIsGranted }

  public func transition(
    stream: UInt64, operation: UInt64, bufferBytes: UInt64, periodBytes: UInt64,
    channels: UInt64
  ) -> Bool {
    service.soundTransition(
      stream: stream, operation: operation, bufferBytes: bufferBytes,
      periodBytes: periodBytes, channels: channels)
  }

  public func consumeOutput(stream: UInt64, bytes: [UInt8]) -> SoundIoAnswer {
    service.soundConsumeOutput(stream: stream, bytes: bytes)
  }

  public func produceInput(stream: UInt64, count: Int) -> SoundInputAnswer {
    service.soundProduceInput(stream: stream, count: count)
  }

  public func schedule(queue: Int, waitingForAudio: Bool) {
    // Queue continuation and bus-master enablement are retried immediately on
    // the lane. Host-audio starvation instead waits for the service readiness
    // callback; rearming it here would be a machine-lane livelock.
    guard !waitingForAudio || (queue != 2 && queue != 3) else { return }
    operations.scheduleContinuation(queue)
  }
}
