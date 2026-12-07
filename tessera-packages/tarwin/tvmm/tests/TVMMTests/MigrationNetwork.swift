#if os(macOS) || os(Linux)
import Foundation
import Synchronization
import Testing

#if os(Linux)
import Glibc
#elseif os(macOS)
import Darwin
#endif

@testable import TVMM
@testable import TVMMLinux


private func streamContains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
  guard !needle.isEmpty, haystack.count >= needle.count else { return false }
  for index in 0...(haystack.count - needle.count)
  where Array(haystack[index..<(index + needle.count)]) == needle {
    return true
  }
  return false
}

private func readExactly(
  _ stream: MigrationNetworkStream, count: Int
) -> [UInt8]? {
  var out: [UInt8] = []
  while out.count < count {
    guard case .bytes(let chunk) = stream.readSome(maximum: count - out.count) else { return nil }
    out.append(contentsOf: chunk)
  }
  return out
}

private func loopbackPair() throws -> (
  listener: MigrationNetworkListener, client: MigrationNetworkStream, server: MigrationNetworkStream
) {
  let listener = try #require(MigrationNetworkListener.listen(host: "127.0.0.1", service: "0"))
  let service = try #require(listener.localService)
  let client = try #require(MigrationNetworkStream.connect(host: "127.0.0.1", service: service))
  let server = try #require(listener.accept())
  return (listener, client, server)
}

@Test func migrationNetworkStreamCarriesBytesWithoutMessageBoundaries() throws {
  let pair = try loopbackPair()
  defer {
    _ = pair.client.close()
    _ = pair.server.close()
    _ = pair.listener.close()
  }

  let first = Array("migration-".utf8)
  let second = Array("byte-stream".utf8)
  #expect(pair.client.writeAll(first))
  #expect(pair.client.writeAll(second))
  var heard: [UInt8] = []
  while heard.count < first.count + second.count {
    guard case .bytes(let chunk) = pair.server.readSome(maximum: 7) else {
      Issue.record("server did not read the stream bytes")
      return
    }
    heard.append(contentsOf: chunk)
  }
  #expect(heard == first + second)

  // A rejected read size consumes no descriptor-operation ownership: the
  // same stream still reads and close later cannot wait on a phantom pin.
  #expect(pair.client.readSome(maximum: 0) == .failure)

  // The reverse direction is independent full-duplex stream state.
  let reply = Array("authenticated-ciphertext".utf8)
  #expect(pair.server.writeAll(reply))
  let answer = try #require(readExactly(pair.client, count: reply.count))
  #expect(answer == reply)

  // A closed peer is a clean stream end after the bytes it already wrote.
  #expect(pair.client.close())
  while true {
    switch pair.server.readSome(maximum: 4096) {
    case .bytes: continue
    case .end: return
    case .wouldBlock:
      Issue.record("blocking read reported nonblocking zero progress")
      return
    case .failure:
      Issue.record("clean peer close became a socket failure")
      return
    }
  }
}


@Test func migrationNetworkReadinessReflectsPendingInputAndConnections() throws {
  let listener = try #require(MigrationNetworkListener.listen(host: "127.0.0.1", service: "0"))
  let service = try #require(listener.localService)
  #expect(listener.wait(timeoutMilliseconds: 0) == [])
  let client = try #require(MigrationNetworkStream.connect(host: "127.0.0.1", service: service))
  #expect(listener.wait(timeoutMilliseconds: 1000)?.contains(.readable) == true)
  let server = try #require(listener.accept())
  defer {
    _ = client.close()
    _ = server.close()
    _ = listener.close()
  }

  #expect(server.wait(for: .readable, timeoutMilliseconds: 0) == [])
  #expect(server.wait(for: .writable, timeoutMilliseconds: 0)?.contains(.writable) == true)
  guard server.setNonblocking(true) else {
    Issue.record("accepted stream did not accept a host scheduling mode change")
    return
  }
  #expect(server.readSome(maximum: 1) == .wouldBlock)
  #expect(server.setNonblocking(false))
  #expect(client.writeAll(Array("ready".utf8)))
  #expect(server.wait(for: .readable, timeoutMilliseconds: 1000)?.contains(.readable) == true)
  #expect(readExactly(server, count: 5) == Array("ready".utf8))
}

@Test func migrationConfidentialRecordsCrossATcpByteStreamInArbitraryChunks() throws {
  let pair = try loopbackPair()
  defer {
    _ = pair.client.close()
    _ = pair.server.close()
    _ = pair.listener.close()
  }

  let secret = try #require(MigrationTransportSecret([UInt8](repeating: 0x5a, count: 32)))
  var source = try #require(
    MigrationConfidentialPeer(role: .source, transport: secret, epoch: 9))
  var destination = try #require(
    MigrationConfidentialPeer(role: .destination, transport: secret, epoch: 9))
  let plaintext = Array("guest memory envelope".utf8) + [0, 1, 2, 3, 4]

  let accepted = source.protectWhenAccepted(plaintext) { ciphertext in
    // The wire must not expose the migration plaintext. This transport test
    // writes the complete record because the stream is blocking; nonblocking
    // production composition first commits it to the output queue.
    #expect(!streamContains(ciphertext, plaintext))
    return pair.client.writeAll(ciphertext)
  }
  guard case .success(true) = accepted else {
    Issue.record("source did not protect and write the record")
    return
  }
  #expect(pair.client.close())

  var messages: [MigrationConfidentialMessage] = []
  var sawEnd = false
  while messages.isEmpty && !sawEnd {
    switch pair.server.readSome(maximum: 5) {
    case .bytes(let chunk):
      switch destination.acceptInput(chunk) {
      case .success(let complete): messages.append(contentsOf: complete)
      case .failure(let error):
        Issue.record("destination rejected authenticated network input: \(error)")
        return
      }
    case .end:
      sawEnd = true
    case .wouldBlock:
      Issue.record("blocking read reported nonblocking zero progress")
      return
    case .failure:
      Issue.record("network read failed before the protected record")
      return
    }
  }
  let message = try #require(messages.first)
  #expect(message.plaintext == plaintext)
  #expect(message.direction == .sourceToDestination)

  // The connection ended exactly at a complete protected record boundary.
  while !sawEnd {
    switch pair.server.readSome(maximum: 5) {
    case .bytes(let chunk):
      if case .failure(let error) = destination.acceptInput(chunk) {
        Issue.record("trailing network bytes failed authentication: \(error)")
        return
      }
    case .end: sawEnd = true
    case .wouldBlock:
      Issue.record("blocking read reported nonblocking zero progress")
      return
    case .failure:
      Issue.record("network read failed after the protected record")
      return
    }
  }
  guard case .success = destination.finishInput() else {
    Issue.record("clean network end was not a complete confidential stream")
    return
  }
}

@Test func migrationNetworkDrainMovesCompleteConfidentialFramesFromTheOutputQueue() throws {
  let pair = try loopbackPair()
  defer {
    _ = pair.client.close()
    _ = pair.server.close()
    _ = pair.listener.close()
  }

  let secret = try #require(MigrationTransportSecret([UInt8](repeating: 0xa5, count: 32)))
  var source = try #require(
    MigrationConfidentialPeer(role: .source, transport: secret, epoch: 11))
  let plaintext = Array("queued confidential frame".utf8)
  let ciphertext = try source.protect(plaintext).get()
  var queue = try #require(MigrationConfidentialOutputQueue(capacity: ciphertext.count))
  let oversizedAccepted = queue.accept(ciphertext + [0])
  let exactAccepted = queue.accept(ciphertext)
  #expect(!oversizedAccepted)
  #expect(exactAccepted)

  let drained = pair.client.drainConfidentialOutput(&queue)
  #expect(!drained.failed && drained.queueIsEmpty)
  #expect(drained.bytesWritten == ciphertext.count)
  #expect(queue.isEmpty)
  #expect(readExactly(pair.server, count: ciphertext.count) == ciphertext)
}


@Test func migrationNetworkStreamsFourMegabytesAtScaleBenchmark() throws {
  let pair = try loopbackPair()
  defer {
    _ = pair.client.close()
    _ = pair.server.close()
    _ = pair.listener.close()
  }

  let blocks = 2048
  let blockBytes = 2048
  let started = ContinuousClock.now
  for block in 0..<blocks {
    let outgoing = (0..<blockBytes).map {
      UInt8(truncatingIfNeeded: block &* 131 &+ $0 &* 17)
    }
    #expect(pair.client.writeAll(outgoing))
    #expect(readExactly(pair.server, count: outgoing.count) == outgoing)
  }
  print(
    "migration network: \(blocks * blockBytes) bytes in \(blocks) application writes over loopback TCP in \(ContinuousClock.now - started)"
  )
}

@Test func migrationNetworkCloseOwnsTheDescriptorAcrossAConcurrentReader() throws {
  let pair = try loopbackPair()
  defer {
    _ = pair.client.close()
    _ = pair.server.close()
    _ = pair.listener.close()
  }

  let server = pair.server
  let outcome = Mutex<MigrationNetworkRead?>(nil)
  let finished = DispatchSemaphore(value: 0)
  let reader = Thread {
    outcome.withLock { $0 = server.readSome(maximum: 1) }
    finished.signal()
  }
  reader.start()
  // Give the reader time to enter recv(2); the close itself is the proof that
  // shutdown wakes that operation rather than closing a reused descriptor under it.
  usleep(20_000)
  #expect(server.close())
  #expect(finished.wait(timeout: .now() + .seconds(5)) == .success)
  #expect(!server.close())
  if case .bytes = outcome.withLock({ $0 }) {
    Issue.record("a close with no byte written produced input")
  }
}

@Test func migrationNetworkCloseReleasesAConcurrentAcceptExactlyOnce() throws {
  let listener = try #require(MigrationNetworkListener.listen(host: "127.0.0.1", service: "0"))
  let outcome = Mutex<Result<MigrationNetworkStream?, Never>?>(nil)
  let finished = DispatchSemaphore(value: 0)
  let accepting = Thread {
    outcome.withLock { $0 = .success(listener.accept()) }
    finished.signal()
  }
  accepting.start()
  usleep(20_000)
  #expect(listener.close())
  #expect(finished.wait(timeout: .now() + .seconds(5)) == .success)
  #expect(!listener.close())
  guard case .some(.success(.none)) = outcome.withLock({ $0 }) else {
    Issue.record("closing an empty listener did not end its pending accept without a stream")
    return
  }
}

@Test func migrationNetworkCloseReleasesAnIndefiniteListenerWait() throws {
  let listener = try #require(MigrationNetworkListener.listen(host: "127.0.0.1", service: "0"))
  let outcome = Mutex<(completed: Bool, events: MigrationNetworkEvents?)>((false, nil))
  let finished = DispatchSemaphore(value: 0)
  let waiting = Thread {
    let events = listener.wait(timeoutMilliseconds: -1)
    outcome.withLock { $0 = (true, events) }
    finished.signal()
  }
  waiting.start()
  usleep(20_000)
  #expect(listener.close())
  #expect(finished.wait(timeout: .now() + .seconds(5)) == .success)
  let result = outcome.withLock { $0 }
  #expect(result.completed)
  #expect(result.events == nil)
}

@Test func migrationNetworkRefusesAnUnopenedServiceWithoutBlockingForever() throws {
  let pair = try loopbackPair()
  let service = try #require(pair.listener.localService)
  _ = pair.listener.close()
  _ = pair.client.close()
  _ = pair.server.close()
  #expect(MigrationNetworkStream.connect(host: "127.0.0.1", service: service) == nil)
}
#endif
