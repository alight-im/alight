// §28.5 polled network device boundary for the kernel debugger. A debug
// image cannot use the stopped system's network service or driver process,
// so it carries a small fixed-storage driver for the device the composition
// chose at boot. Implementations run without interrupts, allocation, locks
// or unbounded waits.

/// The result of polling one device receive ring.
public enum PolledNetworkReceive: Equatable, Sendable {
  /// No complete frame was available.
  case empty
  /// One complete Ethernet frame was copied into the caller's scratch.
  case frame(bytes: UInt64)
  /// Device state or shared ring contents contradict the driver's contract.
  /// The device is failed rather than allowed to deliver torn debugger input.
  case failed
}

/// A polled Ethernet device suitable for the stopped-machine debugger.
/// Frames are Ethernet II frames without the medium's frame check sequence.
public protocol PolledNetworkDevice: ~Copyable {
  /// Largest frame the device can receive or transmit, never more than the
  /// 1,514-byte non-VLAN Ethernet II maximum the debug wire parsers accept.
  var maximumFrameBytes: UInt64 { get }
  /// Whether a bounded wait or device ring validation has permanently failed.
  var failed: Bool { get }

  /// Copy the oldest complete received frame into `buffer`. The buffer is
  /// fixed composition scratch and must hold `maximumFrameBytes`; a smaller
  /// buffer is a composition error and fails the device rather than exposing
  /// a truncated frame as network input.
  mutating func receiveFrame(
    into buffer: UnsafeMutableRawBufferPointer
  ) -> PolledNetworkReceive

  /// Transmit one complete frame. `byte` is a synchronous accessor over the
  /// frame because the debugger endpoint stores outgoing frames in fixed
  /// inline scratch rather than one contiguous public buffer. False means
  /// the frame is outside the device contract or the device failed; the
  /// caller must reset the debugger byte stream rather than treating the
  /// frame as emitted.
  mutating func transmitFrame(length: UInt64, byte: (UInt64) -> UInt8) -> Bool
}
