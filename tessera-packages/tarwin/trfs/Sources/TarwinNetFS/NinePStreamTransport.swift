#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

#if canImport(Darwin) || canImport(Glibc)
/// A `NinePByteTransport` over POSIX byte-stream file descriptors.
///
/// This is the hosted composition boundary for a 9P volume: the process
/// that owns endpoint policy creates and authenticates the connection, then
/// hands its byte stream here. The transport deliberately has no connect,
/// DNS, TLS, credential or reconnect behaviour. It implements only the
/// protocol-facing exact-byte contract: short reads and writes are
/// completed, interrupting signals are retried, end-of-stream and I/O
/// errors fail the operation, and no partial input or output is reported as
/// success.
///
/// Most network endpoints use one full-duplex descriptor. A subprocess or
/// another host composition may instead provide independent read and write
/// descriptors; the protocol contract is identical. Like `NinePClient`, one
/// transport is serialized by its caller. Closing descriptors elsewhere
/// while an operation is blocked is undefined host behaviour; compositions
/// that need cancellation must first provide it in their endpoint layer and
/// then serialize that cancellation with the client. POSIX may raise
/// `SIGPIPE` for a write to a closed pipe or socket; because signal
/// disposition is process-global endpoint policy, the composition rather
/// than this transport chooses and installs it.
public final class NinePFileDescriptorTransport: NinePByteTransport {
  /// The descriptor from which reply bytes are read.
  public let readDescriptor: Int32
  /// The descriptor to which request bytes are written.
  public let writeDescriptor: Int32
  private let closeOnInvalidate: Bool
  private var open = true

  /// Adopts one connected full-duplex stream descriptor. When
  /// `closeOnInvalidate` is true the transport closes it exactly once at
  /// invalidation or destruction; when false descriptor lifetime remains
  /// entirely with the caller. Negative descriptors are refused because zero
  /// is a valid descriptor number on POSIX.
  public convenience init?(fileDescriptor: Int32, closeOnInvalidate: Bool = true) {
    self.init(
      readDescriptor: fileDescriptor, writeDescriptor: fileDescriptor,
      closeOnInvalidate: closeOnInvalidate)
  }

  /// Adopts the two halves of a byte stream. The descriptors may be the
  /// same full-duplex endpoint or independent pipe/file endpoints. Owned
  /// descriptors are each closed at most once, including when both values
  /// are the same descriptor.
  public init?(readDescriptor: Int32, writeDescriptor: Int32, closeOnInvalidate: Bool = true) {
    guard readDescriptor >= 0, writeDescriptor >= 0 else { return nil }
    self.readDescriptor = readDescriptor
    self.writeDescriptor = writeDescriptor
    self.closeOnInvalidate = closeOnInvalidate
  }

  deinit { invalidate() }

  /// Closes owned descriptors exactly once and makes later byte operations
  /// fail. Unowned descriptors are merely detached here; their owner decides
  /// when closing them is safe.
  public func invalidate() {
    guard open else { return }
    open = false
    guard closeOnInvalidate else { return }
    if writeDescriptor == readDescriptor {
      _ = close(writeDescriptor)
    } else {
      _ = close(writeDescriptor)
      _ = close(readDescriptor)
    }
  }

  public func writeAll(_ bytes: [UInt8]) -> Bool {
    guard open else { return false }
    if bytes.isEmpty { return true }
    var done = 0
    while done < bytes.count {
      let written = bytes.withUnsafeBytes { buffer -> Int in
        guard let base = buffer.baseAddress else { return -1 }
        return write(writeDescriptor, base.advanced(by: done), bytes.count - done)
      }
      if written > 0 {
        done += written
      } else if written < 0, errno == EINTR {
        continue
      } else {
        return false
      }
    }
    return done == bytes.count
  }

  public func readAll(_ count: Int) -> [UInt8]? {
    guard open, count >= 0 else { return nil }
    if count == 0 { return [] }
    var result = [UInt8](repeating: 0, count: count)
    var done = 0
    while done < count {
      let amount = result.withUnsafeMutableBytes { buffer -> Int in
        guard let base = buffer.baseAddress else { return -1 }
        return read(readDescriptor, base.advanced(by: done), count - done)
      }
      if amount > 0 {
        done += amount
      } else if amount < 0, errno == EINTR {
        continue
      } else {
        // EOF (`amount == 0`) and every non-interrupted error are stream
        // loss: exact-count 9P framing never exposes the prefix already read.
        return nil
      }
    }
    return result
  }
}
#endif
