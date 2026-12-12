import TarwinNetIPv6
import TarwinIPC
import TarwinIoCompletion
import TarwinObject
import TarwinSyscall

/// Hosted memory owner of one operation's fixed scatter batch. The batch
/// itself is kernel-profile mechanism; this reference only keeps the exact
/// words alive for the hosted object graph. One owner replaces the former
/// per-message allocation without changing vector admission geometry.
private final class DatagramScatterBatchStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let batch: DatagramScatterBatch

  init?(messages: Int, vectors: Int) {
    guard let needed = DatagramScatterBatch.storageWords(messages: messages, vectors: vectors)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let batch = DatagramScatterBatch(formatting: words, messages: messages, vectors: vectors)
    else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.batch = batch
  }

  deinit { words.deallocate() }
}

private struct DatagramDestination {
  let batch: DatagramScatterBatch
  let message: Int
  let source: UnsafeMutableRawBufferPointer?
  func copy(_ message: UdpMessage, interface: UInt32) -> (bytes: UInt64, flags: UInt64) {
    guard var dest = batch.scatter(at: self.message) else { preconditionFailure() }
    let n = min(dest.capacity, message.bytes.count)
    dest.copy(message.bytes.prefix(n))
    if let source {
      storePeer(message.source, port: message.sourcePort, interface: interface, to: source)
    }
    return (UInt64(n), n < message.bytes.count ? 1 : 0)
  }
}

/// Snapshot `messages` of endpoint vectors into one fixed batch. The input
/// arrays are only the hosted descriptor spelling; none is retained. Nil is
/// exactly the former per-message scatter admission refusal: an empty vector
/// list, a nonempty span without memory, too many vectors, or a total byte
/// count that cannot be represented.
private func snapshotDatagramScatterBatch(
  _ messages: [[UnsafeMutableRawBufferPointer]], vectorLimit: Int
) -> DatagramScatterBatchStore? {
  guard !messages.isEmpty else { return nil }
  var vectors = 0
  for spans in messages {
    guard !spans.isEmpty, spans.count <= vectorLimit - vectors else { return nil }
    vectors += spans.count
  }
  guard let store = DatagramScatterBatchStore(messages: messages.count, vectors: vectors)
  else { return nil }
  for (index, spans) in messages.enumerated() {
    guard store.batch.beginMessage(spans: spans.count) else { return nil }
    for span in spans {
      guard store.batch.add(span) else { return nil }
    }
    guard store.batch.complete(index) else { return nil }
  }
  return store
}
func storeNetScalar(
  _ value: UInt64, bytes: Int, at offset: Int, in record: UnsafeMutableRawBufferPointer
) {
  for i in 0..<bytes { record[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
}

/// WaitAll never joins datagrams. Peek retains every message, even on truncation.
public struct DatagramReceive: ~Copyable {
  private enum Targets {
    case one(DatagramDestination)
    case many(DatagramScatterBatch, UnsafeMutableRawBufferPointer)
  }
  private var grant: EndpointGrant<UdpMailbox>
  private let scatterStore: DatagramScatterBatchStore
  private let targets: Targets, peek: Bool
  private init(
    _ grant: consuming EndpointGrant<UdpMailbox>, _ scatterStore: DatagramScatterBatchStore,
    _ targets: Targets, _ peek: Bool
  ) {
    self.grant = consume grant
    self.scatterStore = scatterStore
    self.targets = targets
    self.peek = peek
  }
  public static func begin<P: IoPorts & ~Copyable>(
    call: UInt64, caller: borrowing ProcessExecution, name: UInt64, port: UInt64, key: UInt64,
    flags: UInt32, buffers: [UnsafeMutableRawBufferPointer], source: UnsafeMutableRawBufferPointer?,
    maxVectors: Int, ports: inout P, permitted: Bool,
    resolve: (UnsafePointer<ObjectHeader>) -> UdpMailbox?,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> EndpointIoStart<DatagramReceive> {
    guard call == TarwinCall.endpointReceive || call == TarwinCall.endpointReceiveFrom,
      flags & ~3 == 0
    else { return .unsupported }
    guard caller.exit == nil, permitted else { return .denied }
    guard call == TarwinCall.endpointReceiveFrom
      ? (source?.count == 32 && source?.baseAddress != nil) : source == nil,
      let store = snapshotDatagramScatterBatch([buffers], vectorLimit: maxVectors)
    else { return .invalid }
    return EndpointGrant.acquire(
      caller: caller, name: name, port: port, key: key, rights: 4, ports: &ports,
      resolve: resolve, supports: { _ in true }, retire: retire
    ) { (g: consuming EndpointGrant<UdpMailbox>) in
      DatagramReceive(
        consume g, store,
        .one(DatagramDestination(batch: store.batch, message: 0, source: source)),
        flags & 1 != 0)
    }
  }
  /// The submitter snapshots all descriptors and pins all destinations first.
  /// records is the exact writable array of 56-byte LibTessera Datagrams.
  /// Never reload a pointer/count from it, including while writing results.
  public static func beginMany<P: IoPorts & ~Copyable>(
    call: UInt64, caller: borrowing ProcessExecution, name: UInt64, port: UInt64, key: UInt64,
    flags: UInt32, buffers: [[UnsafeMutableRawBufferPointer]],
    records: UnsafeMutableRawBufferPointer,
    maxMessages: Int, maxVectors: Int, ports: inout P, permitted: Bool,
    resolve: (UnsafePointer<ObjectHeader>) -> UdpMailbox?,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> EndpointIoStart<DatagramReceive> {
    guard call == TarwinCall.endpointReceiveMany, flags & ~3 == 0 else { return .unsupported }
    guard caller.exit == nil, permitted else { return .denied }
    guard !buffers.isEmpty, buffers.count <= maxMessages, buffers.count <= Int.max / 56,
      records.count == buffers.count * 56, records.baseAddress != nil
    else { return .invalid }
    guard let store = snapshotDatagramScatterBatch(buffers, vectorLimit: maxVectors)
    else { return .invalid }
    return EndpointGrant.acquire(
      caller: caller, name: name, port: port, key: key, rights: 4, ports: &ports,
      resolve: resolve, supports: { _ in true }, retire: retire
    ) { (g: consuming EndpointGrant<UdpMailbox>) in
      DatagramReceive(consume g, store, .many(store.batch, records), flags & 1 != 0)
    }
  }
  public func matches(port: UInt64, operation: PortOperation) -> Bool {
    grant.matches(port: port, operation: operation)
  }
  public mutating func poll<P: IoPorts & ~Copyable>(
    at now: UInt64, ports: inout P, permitted: Bool, releasePins: () -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ReceiveProgress {
    guard grant.active else { return .inactive }
    let mailbox = grant.payload
    guard !permitted || mailbox.closed || mailbox.count != 0 else { return .waiting }
    let targets = self.targets
    let peek = self.peek
    grant.finish(at: now, ports: &ports, releasePins: releasePins, retire: retire) {
      var packet = PortPacket()
      guard permitted, !mailbox.closed else {
        packet.error = permitted ? 23 : 4
        packet.subsystem = 6
        return packet
      }
      switch targets {
      case .one(let target):
        let message = mailbox.message(at: 0)
        (packet.result0, packet.aux) = target.copy(message, interface: mailbox.interface)
        packet.result1 = mailbox.receiveTimestamps ? message.receivedAt : 0
        if !peek { mailbox.dequeue(deliveredBytes: Int(packet.result0)) }
      case .many(let batch, let records):
        let n = min(batch.count, mailbox.count)
        for i in 0..<n {
          let target = DatagramDestination(
            batch: batch, message: i,
            source: UnsafeMutableRawBufferPointer(
              rebasing: records[(56 * i + 16)..<(56 * i + 48)]))
          let result = target.copy(mailbox.message(at: peek ? i : 0), interface: mailbox.interface)
          storeNetScalar(result.bytes, bytes: 8, at: i * 56 + 48, in: records)
          storeNetScalar(result.flags, bytes: 4, at: i * 56 + 12, in: records)
          if !peek { mailbox.dequeue(deliveredBytes: Int(result.bytes)) }
        }
        packet.result0 = UInt64(n)
      }
      return packet
    }
    return .finished
  }
  @discardableResult public mutating func withdraw<P: IoPorts & ~Copyable>(
    at now: UInt64, ports: inout P, releasePins: () -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool { grant.withdraw(at: now, ports: &ports, releasePins: releasePins, retire: retire) }
}
