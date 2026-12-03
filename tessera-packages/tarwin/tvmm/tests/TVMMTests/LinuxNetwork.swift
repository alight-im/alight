#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Testing

@testable import TVMM
@testable import TVMMLinux

// A Linux guest on tvmm's NAT (§24.3, VM-048), against listeners of this
// process on the host's loopback.

private let kvmAvailable: Bool = KvmCallGate() != nil

/// A socket bound to a loopback port the host chose, and that port. Its
/// waits end after a while, so a guest that never comes fails the test
/// instead of holding it.
private func listener(_ type: __socket_type) throws -> (descriptor: Int32, port: UInt16) {
  let descriptor = socket(AF_INET, Int32(type.rawValue), 0)
  try #require(descriptor >= 0)
  var name = sockaddr_in()
  name.sin_family = sa_family_t(AF_INET)
  name.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
  var length = socklen_t(MemoryLayout<sockaddr_in>.size)
  let bound = withUnsafeMutablePointer(to: &name) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0
    }
  }
  try #require(bound)
  if type == SOCK_STREAM { try #require(listen(descriptor, 4) == 0) }
  patient(descriptor)
  return (descriptor, UInt16(bigEndian: name.sin_port))
}
private func patient(_ descriptor: Int32) {
  var wait = timeval(tv_sec: 120, tv_usec: 0)
  setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
  setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
}
private func sendAll(_ descriptor: Int32, _ bytes: [UInt8]) -> Bool {
  var offset = 0
  while offset < bytes.count {
    let count = bytes[offset...].withUnsafeBytes {
      send(descriptor, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL))
    }
    guard count > 0 else { return false }
    offset += count
  }
  return true
}

/// Boots Linux with a network device on the NAT. The guest's init takes
/// its lease, pings its router, fetches eight megabytes from a listener
/// here and sends them back to another, fetches a word over UDP, and is
/// refused where nothing listens. Needs the kernel image and initramfs of
/// `tests/linux-guest`.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestReachesTheHostThroughTheNat() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))

  var generator = SystemRandomNumberGenerator()
  let body = (0..<(1 << 20)).flatMap { _ in
    withUnsafeBytes(of: generator.next()) { Array($0) }
  }
  let word = "word-\(UInt32.random(in: 0...UInt32.max))"
  let fetch = try listener(SOCK_STREAM)
  let store = try listener(SOCK_STREAM)
  let datagram = try listener(SOCK_DGRAM)

  final class Seen: @unchecked Sendable {
    var text = ""
    var stored: [UInt8] = []
    var asked = ""
    var acknowledged = false
  }
  let seen = Seen()
  // An HTTP server of one answer.
  let server = try #require(
    HostThread {
      let peer = accept(fetch.descriptor, nil, nil)
      guard peer >= 0 else { return }
      defer { close(peer) }
      patient(peer)
      var request: [UInt8] = []
      var buffer = [UInt8](repeating: 0, count: 4096)
      while Array(request.suffix(4)) != [13, 10, 13, 10] {
        let count = recv(peer, &buffer, buffer.count, 0)
        guard count > 0 else { return }
        request += buffer[..<count]
      }
      let head = "HTTP/1.0 200 OK\r\nContent-Length: \(body.count)\r\n\r\n"
      _ = sendAll(peer, Array(head.utf8) + body)
    })
  // What the guest sends back, to its end.
  let keeper = try #require(
    HostThread {
      let peer = accept(store.descriptor, nil, nil)
      guard peer >= 0 else { return }
      defer { close(peer) }
      patient(peer)
      var buffer = [UInt8](repeating: 0, count: 1 << 16)
      while true {
        let count = recv(peer, &buffer, buffer.count, 0)
        guard count > 0 else { return }
        seen.stored += buffer[..<count]
      }
    })
  // A TFTP server of one block: the word, whatever file is asked for.
  let teller = try #require(
    HostThread {
      var buffer = [UInt8](repeating: 0, count: 1024)
      var name = sockaddr_in()
      var length = socklen_t(MemoryLayout<sockaddr_in>.size)
      func hear() -> Int {
        withUnsafeMutablePointer(to: &name) {
          $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            recvfrom(datagram.descriptor, &buffer, buffer.count, 0, $0, &length)
          }
        }
      }
      let count = hear()
      guard count >= 4, buffer[0] == 0, buffer[1] == 1 else { return }
      seen.asked = String(decoding: buffer[2..<count].prefix { $0 != 0 }, as: UTF8.self)
      let block: [UInt8] = [0, 3, 0, 1] + Array(word.utf8)
      let sent = withUnsafePointer(to: &name) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          sendto(datagram.descriptor, block, block.count, 0, $0, length)
        }
      }
      guard sent == block.count else { return }
      seen.acknowledged = hear() >= 4 && Array(buffer[0..<4]) == [0, 4, 0, 1]
    })

  var fromGuest: [Int32] = [0, 0]
  #expect(pipe(&fromGuest) == 0)
  let output = fromGuest[0]
  let reader = try #require(
    HostThread {
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(output, &buffer, buffer.count)
        guard count > 0 else { return }
        seen.text += String(decoding: buffer[..<count], as: UTF8.self)
      }
    })

  var network = HostMachineNetwork(mac: HostMachineNetwork.mac(instance: "network-test"))
  network.nat.hostLoopback = true
  network.nat.resolver = 0x7f00_0035
  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 256 << 20)
  configuration.cpus = 2
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine =
    "console=hvc0 quiet panic=-1 tvmm.net=\(fetch.port),\(store.port),\(datagram.port)"
  configuration.network = network
  configuration.consoleOutput = fromGuest[1]
  let end = LinuxGuest.run(configuration)
  close(fromGuest[1])
  reader.join()
  // A guest that never connected leaves the listeners waiting: end them.
  for descriptor in [fetch.descriptor, store.descriptor, datagram.descriptor] {
    shutdown(descriptor, Int32(SHUT_RDWR))
  }
  server.join()
  keeper.join()
  teller.join()
  for descriptor in [fromGuest[0], fetch.descriptor, store.descriptor, datagram.descriptor] {
    close(descriptor)
  }

  #expect(end == .success(.shutdown))
  // The lease is the NAT's: the guest's address, its router and name server.
  func dotted(_ address: UInt32) -> String {
    (0..<4).map { String(address >> (24 - $0 * 8) & 0xff) }.joined(separator: ".")
  }
  let nat = network.nat
  #expect(
    seen.text.contains(
      "tvmm-guest-lease:\(dotted(nat.guest)):\(dotted(nat.gateway)):\(dotted(nat.nameServer)):\(nat.prefix):"
    ))
  #expect(seen.text.contains("tvmm-guest-echo"))
  #expect(seen.text.contains("tvmm-guest-fetched:\(body.count):"))
  #expect(seen.text.contains("tvmm-guest-stored"))
  #expect(seen.stored == body)
  #expect(seen.asked == "word" && seen.acknowledged)
  #expect(seen.text.contains("tvmm-guest-datagram:\(word):"))
  #expect(seen.text.contains("tvmm-guest-refused"))
}

/// A console whose reader thread hands the text so far to `seen`.
private final class Console: @unchecked Sendable {
  var toGuest: [Int32] = [0, 0]
  var fromGuest: [Int32] = [0, 0]
  var text = ""
  private var reader: HostThread?

  init(_ seen: @escaping @Sendable (Console) -> Void) throws {
    #expect(pipe(&toGuest) == 0 && pipe(&fromGuest) == 0)
    let output = fromGuest[0]
    let console = self
    reader = HostThread {
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(output, &buffer, buffer.count)
        guard count > 0 else { return }
        console.text += String(decoding: buffer[..<count], as: UTF8.self)
        seen(console)
      }
    }
    if reader == nil { throw LinuxGuestError.host }
  }
  func finish() {
    close(fromGuest[1])
    reader?.join()
    for descriptor in [fromGuest[0], toGuest[0], toGuest[1]] { close(descriptor) }
  }
}

/// A Linux guest with four processors takes four queue pairs through the
/// control queue (§24.3 "Multi-queue", VM-049), fetches on every processor
/// at once and hears each answer on its processor's pair, then listens to
/// everything and changes its station address, and the link still serves it.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestUsesAQueuePairForEachProcessor() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  let body = (0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 13) }
  let fetch = try listener(SOCK_STREAM)
  final class Served: @unchecked Sendable {
    let lock = NSLock()
    var count = 0
    var threads: [HostThread] = []
  }
  let served = Served()
  // Every connection is answered at once, each by its own thread.
  let server = try #require(
    HostThread {
      while true {
        let peer = accept(fetch.descriptor, nil, nil)
        guard peer >= 0 else { return }
        patient(peer)
        let answer = HostThread {
          defer { close(peer) }
          var request: [UInt8] = []
          var buffer = [UInt8](repeating: 0, count: 4096)
          while Array(request.suffix(4)) != [13, 10, 13, 10] {
            let count = recv(peer, &buffer, buffer.count, 0)
            guard count > 0 else { return }
            request += buffer[..<count]
          }
          let head = "HTTP/1.0 200 OK\r\nContent-Length: \(body.count)\r\n\r\n"
          if sendAll(peer, Array(head.utf8) + body) { served.lock.withLock { served.count += 1 } }
        }
        if let answer { served.threads.append(answer) } else { close(peer) }
      }
    })

  let console = try Console { _ in }
  var network = HostMachineNetwork(mac: HostMachineNetwork.mac(instance: "network-queues"))
  network.nat.hostLoopback = true
  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 256 << 20)
  configuration.cpus = 4
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.netqueues=\(fetch.port)"
  configuration.network = network
  configuration.consoleOutput = console.fromGuest[1]
  configuration.consoleInput = console.toGuest[0]
  let end = LinuxGuest.run(configuration)
  console.finish()
  shutdown(fetch.descriptor, Int32(SHUT_RDWR))
  server.join()
  for thread in served.threads { thread.join() }
  close(fetch.descriptor)

  #expect(end == .success(.shutdown))
  #expect(console.text.contains("tvmm-guest-queues:4:4:"))
  #expect(console.text.contains("tvmm-guest-parallel:\(body.count * 4):"))
  // Answers came in on every pair, not all on the first.
  #expect(console.text.contains("tvmm-guest-inputs:4:"))
  #expect(console.text.contains("tvmm-guest-renamed:52:54:00:9a:bc:de:\(body.count):"))
  #expect(served.count == 5)
}

/// A snapshot carries the network device (§24.4): a guest that has its
/// lease and has used the link is snapshotted and stopped, and the machine
/// restored from it, on a NAT that knows none of its flows, fetches again
/// without asking for anything anew.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestKeepsItsNetworkDeviceAcrossASnapshot() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-network-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let volume = try #require(LinuxSnapshotDirectory(path: scratch.path))

  let body = (0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7) }
  let fetch = try listener(SOCK_STREAM)
  final class Served: @unchecked Sendable { var count = 0 }
  let served = Served()
  let server = try #require(
    HostThread {
      while true {
        let peer = accept(fetch.descriptor, nil, nil)
        guard peer >= 0 else { return }
        defer { close(peer) }
        patient(peer)
        var request: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        while Array(request.suffix(4)) != [13, 10, 13, 10] {
          let count = recv(peer, &buffer, buffer.count, 0)
          guard count > 0 else { return }
          request += buffer[..<count]
        }
        let head = "HTTP/1.0 200 OK\r\nContent-Length: \(body.count)\r\n\r\n"
        if sendAll(peer, Array(head.utf8) + body) { served.count += 1 }
      }
    })

  final class Outcome: @unchecked Sendable {
    var snapshot: Result<TvmmSnapshotManifest, TvmmSnapshotError>?
    var done = false
    let volume: LinuxSnapshotDirectory
    init(_ volume: LinuxSnapshotDirectory) { self.volume = volume }
  }
  let outcome = Outcome(volume)
  let control = HostMachineControl()
  let first = try Console { console in
    guard !outcome.done, console.text.contains("tvmm-guest-ready") else { return }
    outcome.done = true
    outcome.snapshot = control.snapshot(identifier: 1, stopping: true, to: outcome.volume)
  }
  var network = HostMachineNetwork(mac: HostMachineNetwork.mac(instance: "network-snapshot"))
  network.nat.hostLoopback = true
  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 128 << 20)
  configuration.cpus = 2
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.net=\(fetch.port),0,0 tvmm.netagain"
  configuration.network = network
  configuration.consoleOutput = first.fromGuest[1]
  configuration.consoleInput = first.toGuest[0]
  configuration.control = control
  let firstEnd = LinuxGuest.run(configuration)
  first.finish()
  #expect(firstEnd == .success(.stopped))
  _ = try #require(outcome.snapshot).get()
  #expect(first.text.contains("tvmm-guest-fetched:\(body.count):"))

  let word = "typed-\(UInt32.random(in: 0...UInt32.max))"
  let second = try Console { _ in }
  configuration.consoleOutput = second.fromGuest[1]
  configuration.consoleInput = second.toGuest[0]
  configuration.control = nil
  configuration.restore = HostMachineRestore(volume: volume, identifier: 1)
  let line = Array((word + "\n").utf8)
  _ = write(second.toGuest[1], line, line.count)
  let secondEnd = LinuxGuest.run(configuration)
  second.finish()
  shutdown(fetch.descriptor, Int32(SHUT_RDWR))
  server.join()
  close(fetch.descriptor)
  #expect(secondEnd == .success(.shutdown))
  #expect(second.text.contains("tvmm-guest-again:\(word):\(body.count):"))
  // It did not boot again, and took no second lease.
  #expect(!second.text.contains("tvmm-guest-lease"))
  #expect(served.count == 2)

  // The network device is part of the machine's shape.
  var other = configuration
  other.network = nil
  let refused = try Console { _ in }
  other.consoleOutput = refused.fromGuest[1]
  other.consoleInput = refused.toGuest[0]
  let refusedEnd = LinuxGuest.run(other)
  refused.finish()
  #expect(refusedEnd == .failure(.snapshot(.mismatch)))
}

/// Every machine has the host's entropy (§24.3 virtio-rng, VM-050): Linux
/// takes the device as its hardware random source and reads of it return
/// bytes that differ from read to read, in amounts past one request's
/// bound. Needs a kernel with the virtio-rng driver, built in or in the
/// initramfs (`tests/linux-guest/make-initrd.sh`).
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestDrawsEntropyFromTheMachine() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  let console = try Console { _ in }
  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 128 << 20)
  configuration.cpus = 2
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.entropy"
  configuration.consoleOutput = console.fromGuest[1]
  configuration.consoleInput = console.toGuest[0]
  let end = LinuxGuest.run(configuration)
  console.finish()
  #expect(end == .success(.shutdown))

  func field(_ marker: String) -> [Substring]? {
    guard let line = console.text.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix(marker) })
    else { return nil }
    return Array(line.dropFirst(marker.count).split(separator: ":", omittingEmptySubsequences: false))
  }
  // The source is a virtio device, not one of the processor's or none.
  let source = try #require(field("tvmm-guest-source:"))
  #expect(source.first?.hasPrefix("virtio_rng") == true)
  let draws = try #require(field("tvmm-guest-entropy:"))
  try #require(draws.count >= 2)
  #expect(draws[0].count == 64 && draws[1].count == 64)
  #expect(draws[0] != draws[1])
  #expect(draws[0].contains { $0 != "0" } && draws[1].contains { $0 != "0" })
  #expect(field("tvmm-guest-entropy-bytes:")?.first == "262144")
}
#endif
