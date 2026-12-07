#if canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Darwin)
  import Darwin
#endif
import TarwinPanicRecovery

// Tarwin §30.3: the host's end of the recovery cable (decisions PN-053,
// PN-054). The device's end is `RecoveryLink`; this is the byte stream the
// host program reads frames from and writes them to.

/// An ordered byte stream to a device in recovery.
public protocol RecoveryHostStream {
  /// Read at least one byte and at most `buffer.count`; the number read.
  /// Nil when the stream has ended or stayed silent longer than it waits.
  mutating func read(into buffer: UnsafeMutableRawBufferPointer) -> Int?
  /// Write every byte of `bytes`.
  mutating func write(_ bytes: UnsafeRawBufferPointer) -> Bool
}

/// A stream over an open file descriptor: a serial port, a USB serial
/// function, a socket. It is either end of the cable: the host's
/// (`RecoveryHostStream`) and, for a recovery kernel that runs as a process,
/// the device's (`RecoveryLink`).
///
/// The stream puts the descriptor in non-blocking mode so that a full
/// transmit buffer cannot outwait `waitMilliseconds` behind a blocking write.
/// The descriptor remains the caller's to close.
public struct FileDescriptorStream: RecoveryHostStream, RecoveryLink {
  public let descriptor: Int32
  /// How long a read or a blocked write waits for the other end.
  public var waitMilliseconds: Int32
  /// The other end closed the stream, or the descriptor failed.
  public private(set) var ended = false

  public init(descriptor: Int32, waitMilliseconds: Int32) {
    self.descriptor = descriptor
    self.waitMilliseconds = waitMilliseconds
    let flags = fcntl(descriptor, F_GETFL)
    if flags >= 0 { _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) }
    #if canImport(Darwin)
      var on: Int32 = 1
      _ = setsockopt(
        descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    #endif
  }

  private mutating func wait(for events: Int32) -> Bool {
    var entry = pollfd(fd: descriptor, events: Int16(events), revents: 0)
    while true {
      let ready = poll(&entry, 1, waitMilliseconds)
      if ready > 0 { return true }
      if ready == 0 { return false }
      guard errno == EINTR else {
        ended = true
        return false
      }
    }
  }

  public mutating func read(into buffer: UnsafeMutableRawBufferPointer) -> Int? {
    guard !ended, buffer.count > 0 else { return nil }
    while true {
      guard wait(for: POLLIN) else { return nil }
      let count = Glue.read(descriptor, buffer.baseAddress, buffer.count)
      if count > 0 { return count }
      if count < 0, errno == EINTR || errno == EAGAIN { continue }
      ended = true
      return nil
    }
  }

  public mutating func write(_ bytes: UnsafeRawBufferPointer) -> Bool {
    var sent = 0
    while sent < bytes.count, !ended {
      let rest = UnsafeRawBufferPointer(rebasing: bytes[sent...])
      let count = Glue.write(descriptor, rest.baseAddress, rest.count)
      if count > 0 {
        sent += count
      } else if count < 0, errno == EINTR {
        continue
      } else if count < 0, errno == EAGAIN {
        guard wait(for: POLLOUT) else { return false }
      } else {
        ended = true
      }
    }
    return sent == bytes.count
  }

  // `RecoveryLink`: the device's end fills the whole buffer.
  public mutating func receive(into buffer: UnsafeMutableRawBufferPointer) -> Bool {
    var filled = 0
    while filled < buffer.count {
      guard let count = read(into: UnsafeMutableRawBufferPointer(rebasing: buffer[filled...]))
      else { return false }
      filled += count
    }
    return true
  }

  public mutating func send(_ bytes: UnsafeRawBufferPointer) -> Bool { write(bytes) }
}

/// The C calls, apart from the methods of the same names above.
enum Glue {
  static func read(_ descriptor: Int32, _ to: UnsafeMutableRawPointer?, _ count: Int) -> Int {
    #if canImport(Glibc)
      return Glibc.read(descriptor, to, count)
    #elseif canImport(Musl)
      return Musl.read(descriptor, to, count)
    #else
      return Darwin.read(descriptor, to, count)
    #endif
  }

  /// A write that does not raise SIGPIPE when the other end of a socket has
  /// gone; a descriptor that is not a socket is written plainly.
  static func write(_ descriptor: Int32, _ from: UnsafeRawPointer?, _ count: Int) -> Int {
    #if canImport(Glibc)
      let sent = Glibc.send(descriptor, from, count, Int32(MSG_NOSIGNAL))
      if sent >= 0 || errno != ENOTSOCK { return sent }
      return Glibc.write(descriptor, from, count)
    #elseif canImport(Musl)
      let sent = Musl.send(descriptor, from, count, Int32(MSG_NOSIGNAL))
      if sent >= 0 || errno != ENOTSOCK { return sent }
      return Musl.write(descriptor, from, count)
    #else
      return Darwin.write(descriptor, from, count)
    #endif
  }
}

/// Why a device could not be opened.
public enum RecoveryDeviceOpenFailure: Error, Equatable, Sendable {
  /// The path could not be opened or connected to; the value is `errno`.
  case open(Int32)
  /// A terminal that would not take raw mode or the speed asked.
  case terminal(Int32)
  /// A socket path longer than a socket address holds.
  case pathTooLong
}

/// The `termios` speed value for `bitsPerSecond`, or nil when the platform's
/// serial API has no such speed. Darwin encodes rates numerically; Linux and
/// musl encode them as the `B…` constants, so passing the rate itself would
/// program garbage or be refused even though both systems call the result a
/// `speed_t`.
func termiosBaudValue(_ bitsPerSecond: UInt32) -> speed_t? {
  #if canImport(Darwin)
    return bitsPerSecond == 0 ? nil : speed_t(bitsPerSecond)
  #else
    switch bitsPerSecond {
    case 50: return speed_t(B50)
    case 75: return speed_t(B75)
    case 110: return speed_t(B110)
    case 134: return speed_t(B134)
    case 150: return speed_t(B150)
    case 200: return speed_t(B200)
    case 300: return speed_t(B300)
    case 600: return speed_t(B600)
    case 1_200: return speed_t(B1200)
    case 1_800: return speed_t(B1800)
    case 2_400: return speed_t(B2400)
    case 4_800: return speed_t(B4800)
    case 9_600: return speed_t(B9600)
    case 19_200: return speed_t(B19200)
    case 38_400: return speed_t(B38400)
    case 57_600: return speed_t(B57600)
    case 115_200: return speed_t(B115200)
    case 230_400: return speed_t(B230400)
    case 460_800: return speed_t(B460800)
    case 500_000: return speed_t(B500000)
    case 576_000: return speed_t(B576000)
    case 921_600: return speed_t(B921600)
    case 1_000_000: return speed_t(B1000000)
    case 1_152_000: return speed_t(B1152000)
    case 1_500_000: return speed_t(B1500000)
    case 2_000_000: return speed_t(B2000000)
    case 2_500_000: return speed_t(B2500000)
    case 3_000_000: return speed_t(B3000000)
    case 3_500_000: return speed_t(B3500000)
    case 4_000_000: return speed_t(B4000000)
    default: return nil
    }
  #endif
}

/// Open the cable to a device.
///
/// `path` is a character device (a serial port, a USB serial function), put
/// into raw 8-bit mode with no flow control and, when `speed` is given, that
/// speed in bits per second; or `unix:` followed by the path of a Unix
/// stream socket (an emulator's serial port, a recovery kernel running as a
/// process). A speed the platform cannot express is refused before the
/// terminal is changed. The caller closes the stream's descriptor.
public func openRecoveryDevice(
  _ path: String, speed: UInt32? = nil, waitMilliseconds: Int32
) throws(RecoveryDeviceOpenFailure) -> FileDescriptorStream {
  let prefix = "unix:"
  if path.hasPrefix(prefix) {
    let name = Array(path.utf8.dropFirst(prefix.utf8.count))
    var address = sockaddr_un()
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard name.count < capacity else { throw .pathTooLong }
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
    #if canImport(Darwin)
      let kind = SOCK_STREAM
    #else
      let kind = Int32(SOCK_STREAM.rawValue)
    #endif
    let descriptor = socket(AF_UNIX, kind, 0)
    guard descriptor >= 0 else { throw .open(errno) }
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else {
      let why = errno
      close(descriptor)
      throw .open(why)
    }
    return FileDescriptorStream(descriptor: descriptor, waitMilliseconds: waitMilliseconds)
  }
  // Open non-blocking as well as without making this the controlling
  // terminal: a physically absent serial line must not leave the operator's
  // recovery tool stuck inside `open` before raw mode can even be requested.
  // `FileDescriptorStream` keeps the descriptor non-blocking for the cable's
  // bounded reads and writes.
  let descriptor = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
  guard descriptor >= 0 else { throw .open(errno) }
  if isatty(descriptor) == 1 {
    var settings = termios()
    var ok = tcgetattr(descriptor, &settings) == 0
    if ok {
      cfmakeraw(&settings)
      settings.c_cflag |= tcflag_t(CLOCAL | CREAD)
      settings.c_cflag &= ~tcflag_t(CRTSCTS)
      if let speed {
        if let baud = termiosBaudValue(speed) {
          ok = cfsetspeed(&settings, baud) == 0
        } else {
          errno = EINVAL
          ok = false
        }
      }
    }
    if ok { ok = tcsetattr(descriptor, TCSANOW, &settings) == 0 }
    guard ok else {
      let why = errno
      close(descriptor)
      throw .terminal(why)
    }
  }
  return FileDescriptorStream(descriptor: descriptor, waitMilliseconds: waitMilliseconds)
}
