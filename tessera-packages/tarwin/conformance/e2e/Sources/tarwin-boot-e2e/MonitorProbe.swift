import BootChainEvidence
import Foundation

#if canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Darwin)
  import Darwin
#endif

/// A client of QEMU's human monitor on a UNIX socket
/// (`-monitor unix:<path>,server=on,wait=off`).
struct Monitor {
  private let descriptor: Int32
  private static let prompt = Array("(qemu) ".utf8)

  init?(path: String) {
    #if os(Linux)
      let stream = Int32(SOCK_STREAM.rawValue)
    #else
      let stream = SOCK_STREAM
    #endif
    let descriptor = socket(AF_UNIX, stream, 0)
    guard descriptor >= 0 else { return nil }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard bytes.count < capacity else {
      close(descriptor)
      return nil
    }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else {
      close(descriptor)
      return nil
    }
    var limit = timeval(tv_sec: 30, tv_usec: 0)
    setsockopt(
      descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    self.descriptor = descriptor
    guard untilPrompt() != nil else {
      close(descriptor)
      return nil
    }
  }

  func shut() { close(descriptor) }

  /// Everything the monitor writes up to its next prompt; nil when it closes
  /// or stays silent first.
  private func untilPrompt() -> [UInt8]? {
    var output: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 65536)
    while true {
      let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
      guard count > 0 else { return nil }
      output.append(contentsOf: buffer[..<count])
      if output.count >= Self.prompt.count, output.suffix(Self.prompt.count).elementsEqual(Self.prompt) {
        return output
      }
    }
  }

  /// Run one monitor command and return what it printed.
  func command(_ text: String) -> String? {
    let line = Array((text + "\n").utf8)
    let sent = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    guard sent == line.count, let output = untilPrompt() else { return nil }
    return String(decoding: output, as: UTF8.self)
  }

  /// Send a command whose answer is the monitor going away.
  func last(_ text: String) {
    let line = Array((text + "\n").utf8)
    _ = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
  }
}

/// The hexadecimal number that follows `label` in monitor output.
func number(after label: String, in text: String) -> UInt64? {
  guard let range = text.firstRange(of: label) else { return nil }
  var rest = text[range.upperBound...].drop { $0 == " " }
  if rest.hasPrefix("0x") { rest = rest.dropFirst(2) }
  let digits = rest.prefix { $0.isHexDigit }
  return UInt64(digits, radix: 16)
}

/// Read the stage the composed kernel published out of a running machine.
///
///   kernel-stage <monitor socket> <scratch file> <ram base> <ram bytes> [--quit]
///
/// The kernel's record page is inside its image, and a kernel that stopped
/// (idle, refusal or halt) still executes inside its image: the pages around
/// the boot processor's program counter are read first. Only when no stage
/// word is there is the whole of memory read, in pieces. Prints `stage
/// <name>` (`none` when no word is published) and exits 0; 2 when the
/// monitor could not be used. With `--quit` the machine is ended afterwards.
func kernelStage(_ arguments: [String]) -> Never {
  let quit = arguments.contains("--quit")
  let positional = arguments.filter { $0 != "--quit" }
  func parse(_ text: String) -> UInt64? {
    text.hasPrefix("0x") ? UInt64(text.dropFirst(2), radix: 16) : UInt64(text)
  }
  guard positional.count == 4, let base = parse(positional[2]), let size = parse(positional[3]),
    size > 0
  else { fail("usage: kernel-stage <monitor socket> <scratch file> <ram base> <ram bytes> [--quit]") }
  let scratch = positional[1]
  guard let monitor = Monitor(path: positional[0]) else {
    fail("cannot use the monitor at " + positional[0])
  }
  defer { try? FileManager.default.removeItem(atPath: scratch) }
  guard monitor.command("stop") != nil else { fail("the monitor went away") }

  let granule = UInt64(KernelStage.pageGranule)
  let end = base + size
  /// The stage word in [start, start + count), clipped to memory.
  func find(_ start: UInt64, _ count: UInt64) -> (KernelStage, UInt64)? {
    let low = max(start, base) & ~(granule - 1)
    let high = min(start + count, end)
    guard low < high else { return nil }
    try? FileManager.default.removeItem(atPath: scratch)
    guard monitor.command("pmemsave 0x\(String(low, radix: 16)) \(high - low) \"\(scratch)\"") != nil,
      let memory = try? Data(contentsOf: URL(fileURLWithPath: scratch), options: .mappedIfSafe)
    else { return nil }
    return memory.withUnsafeBytes { bytes in
      KernelStage.find(inPages: bytes).map { ($0.stage, low + UInt64($0.offset)) }
    }
  }

  var found: (KernelStage, UInt64)?
  let counter = monitor.programCounter()
  if let counter {
    // With translation on the counter is virtual; with it off the monitor
    // reports the address unmapped or returns it unchanged.
    var physical = counter
    if let answer = monitor.command("gva2gpa 0x\(String(counter, radix: 16))"),
      let translated = number(after: "gpa:", in: answer)
    {
      physical = translated
    }
    let window: UInt64 = 64 << 20
    found = find(physical > window ? physical - window : 0, 2 * window)
  }
  if found == nil {
    let piece: UInt64 = 256 << 20
    var start = base
    while start < end, found == nil {
      found = find(start, piece)
      start += piece
    }
  }
  if quit { monitor.last("quit") } else { _ = monitor.command("cont") }
  monitor.shut()

  if let counter { print("counter 0x" + String(counter, radix: 16)) }
  guard let (stage, address) = found else {
    print("stage none")
    exit(0)
  }
  print("word 0x" + String(address, radix: 16))
  switch stage {
  case .physical: print("stage physical")
  case .virtual: print("stage virtual")
  case .established: print("stage established")
  case .memory: print("stage memory")
  case .scheduled: print("stage scheduled")
  case .preempted: print("stage preempted")
  case .other(let number): print("stage " + String(KernelStage.mark | UInt64(number), radix: 16))
  }
  exit(0)
}

extension Monitor {
  /// The boot processor's program counter.
  func programCounter() -> UInt64? {
    guard let registers = command("info registers") else { return nil }
    return number(after: "PC=", in: registers) ?? number(after: "RIP=", in: registers)
      ?? number(after: " pc ", in: registers)
  }
}

/// Print the boot processor's program counter of a running machine.
///
///   counter <monitor socket>
func programCounter(_ arguments: [String]) -> Never {
  guard arguments.count == 1 else { fail("usage: counter <monitor socket>") }
  guard let monitor = Monitor(path: arguments[0]), let counter = monitor.programCounter() else {
    exit(1)
  }
  monitor.shut()
  print("0x" + String(counter, radix: 16))
  exit(0)
}

/// End a running machine through its monitor.
///
///   end-machine <monitor socket>
func endMachine(_ arguments: [String]) -> Never {
  guard arguments.count == 1 else { fail("usage: end-machine <monitor socket>") }
  guard let monitor = Monitor(path: arguments[0]) else { exit(1) }
  monitor.last("quit")
  monitor.shut()
  exit(0)
}
