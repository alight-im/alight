import LibTesseraNative
import LibTesseraTarwin
import TarwinUpdate

// Tarwin §29.1 with LibTessera.md section 15: the update service's train
// connection over a stream endpoint. `HttpTrainSource` speaks HTTP/1.1;
// this is the byte stream it asks the kernel's network endpoint objects
// for. The endpoint and the completion port are private to one connection,
// so no completion of another operation can be mistaken for it.

/// A blocking `TrainConnection` over one LibTessera TCP endpoint.
///
/// Every endpoint operation is synchronous at this boundary even though the
/// kernel carries it asynchronously: the request is submitted with a private
/// completion port and key, and the call waits for exactly that completion
/// before it returns. In particular a send or receive buffer remains in
/// place for the whole asynchronous operation, as LibTessera requires.
///
/// The type deliberately exposes the transport errors only as the nil/false
/// results of `TrainConnection`; `lastError` keeps the structured cause for
/// the update service's diagnostics without making the transport protocol
/// depend on LibTessera.
public final class EndpointTrainConnection<G: NativeGate>: TrainConnection {
  /// The LibTessera instance this connection uses. It is stored rather than
  /// shared so the owner decides which native gate and image supply the
  /// update service's calls.
  public var tessera: LibTessera<G>
  /// The server endpoint. Only its family, address, port and scope are used;
  /// the connection is always TCP.
  public let remote: NetAddress
  /// The last structured failure, including a network completion's error.
  public private(set) var lastError: TesseraError?

  private var endpoint = Handle.invalid
  private var port = Handle.invalid
  private var nextKey: UInt64 = 1

  public init(gate: G, remote: NetAddress) {
    tessera = LibTessera(gate: gate)
    self.remote = remote
  }

  public init(tessera: consuming LibTessera<G>, remote: NetAddress) {
    self.tessera = tessera
    self.remote = remote
  }

  deinit { close() }

  /// Whether the endpoint is open. Opening again first drops the old one.
  public var isOpen: Bool { endpoint.isValid }

  private func takeKey() -> UInt64 {
    let key = nextKey
    nextKey = nextKey &+ 1
    if nextKey == 0 { nextKey = 1 }
    return key
  }

  private func internalFailure() {
    lastError = TesseraError(.internal, subsystem: .libTessera)
  }

  /// Wait for the one completion of the operation submitted with `key`.
  /// The port is private and operations never overlap, so a different key,
  /// a split completion, a completion of another kind or a missing record
  /// is a transport failure rather than something to skip.
  private func completion(for key: UInt64) -> Completion? {
    guard port.isValid else {
      internalFailure()
      return nil
    }
    var record = Completion()
    var count = 0
    var failure: TesseraError?
    withUnsafeMutablePointer(to: &record) { one in
      do throws(TesseraError) {
        count = try tessera.portWait(
          port, out: UnsafeMutableBufferPointer(start: one, count: 1),
          deadline: Deadline.never)
      } catch {
        failure = error
      }
    }
    if let failure {
      lastError = failure
      return nil
    }
    guard count == 1, record.key == key, record.kind == .net, !record.hasMore else {
      internalFailure()
      return nil
    }
    if let error = record.error {
      lastError = error
      return nil
    }
    return record
  }

  /// Connect a fresh endpoint. Any earlier connection is closed first, as
  /// `TrainConnection.open` requires.
  public func open() -> Bool {
    close()
    lastError = nil
    nextKey = 1
    guard let family = remote.family else {
      lastError = TesseraError(.invalidArgument, subsystem: .libTessera)
      return false
    }
    do throws(TesseraError) {
      port = try tessera.portCreate()
      endpoint = try tessera.endpointCreate(family: family, protocol: .tcp)
      let key = takeKey()
      try tessera.endpointConnect(endpoint, address: remote, port: port, key: key)
      guard completion(for: key) != nil else {
        close()
        return false
      }
      return true
    } catch {
      lastError = error
      close()
      return false
    }
  }

  /// Send a prefix of `bytes`. The buffer list and the bytes themselves are
  /// retained by this frame until the completion has arrived, satisfying the
  /// endpoint call's lifetime rule without a copy.
  public func send(_ bytes: UnsafeRawBufferPointer) -> Int? {
    guard endpoint.isValid, port.isValid, !bytes.isEmpty else { return nil }
    var first = Buffer(bytes)
    return withUnsafePointer(to: &first) { one in
      let buffers = UnsafeBufferPointer(start: one, count: 1)
      do throws(TesseraError) {
        let key = takeKey()
        try tessera.endpointSend(
          endpoint, buffers: buffers, flags: .push, port: port, key: key)
        guard let done = completion(for: key) else { return nil }
        guard done.result0 <= UInt64(bytes.count) else {
          internalFailure()
          return nil
        }
        return Int(done.result0)
      } catch {
        lastError = error
        return nil
      }
    }
  }

  /// Receive what the stream has now. A successful zero-length completion is
  /// the peer's finish and is returned as zero, as `TrainConnection` asks.
  public func receive(into buffer: UnsafeMutableRawBufferPointer) -> Int? {
    guard endpoint.isValid, port.isValid, !buffer.isEmpty else { return nil }
    var first = Buffer(buffer)
    return withUnsafePointer(to: &first) { one in
      let buffers = UnsafeBufferPointer(start: one, count: 1)
      do throws(TesseraError) {
        let key = takeKey()
        try tessera.endpointReceive(endpoint, buffers: buffers, port: port, key: key)
        guard let done = completion(for: key) else { return nil }
        guard done.result0 <= UInt64(buffer.count) else {
          internalFailure()
          return nil
        }
        return Int(done.result0)
      } catch {
        lastError = error
        return nil
      }
    }
  }

  /// Finish and close the endpoint, then close its completion port. Close is
  /// idempotent. Errors are intentionally consumed: after the handles are
  /// closed there is no connection left for the caller to act on, and the
  /// error of a close cannot make the bytes already exchanged untrue.
  public func close() {
    if endpoint.isValid {
      try? tessera.endpointShutdown(endpoint, how: .both)
      try? tessera.handleClose(endpoint)
      endpoint = .invalid
    }
    if port.isValid {
      try? tessera.handleClose(port)
      port = .invalid
    }
  }
}
