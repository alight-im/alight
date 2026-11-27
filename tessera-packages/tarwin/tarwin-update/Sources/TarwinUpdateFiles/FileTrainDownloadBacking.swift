import LibTesseraNative
import LibTesseraTarwin
import TarwinUpdate

// Tarwin §29.1 with LibTessera.md section 14: the byte storage behind a
// train download. `JournaledTrainDownloadStore` supplies the journal and
// ordering; this adapter supplies exact positional file operations and a
// durability flush over a File handle. The file and completion port are
// private to one backing, so no completion of another operation can be
// mistaken for it.

/// A blocking `TrainDownloadBacking` over one LibTessera File handle.
///
/// File reads, writes and syncs are asynchronous kernel operations. Each is
/// submitted with a private completion port and key and this call waits for
/// exactly that completion before answering, so the caller's byte buffer and
/// buffer list remain in place for the operation as LibTessera requires.
/// Reads and writes are exact: a short transfer is false, never a partial
/// success. `flush` waits for a `.all` file sync, so journal metadata as well
/// as data is durable before the record that depends on it is acknowledged.
///
/// Initialization consumes `file`: the backing closes it and its private
/// port when it ends. The update service opens or maps the file before
/// constructing this adapter; the adapter deliberately does not truncate or
/// resize it, because those are policy of the service that owns the download.
public final class FileTrainDownloadBacking<G: NativeGate>: TrainDownloadBacking {
  /// The LibTessera instance this backing uses. It is stored rather than
  /// shared so the owner decides which native gate and image supply the
  /// update service's calls.
  public var tessera: LibTessera<G>
  /// The open file behind the download.
  public private(set) var file: Handle
  /// The last structured failure, including a file completion's error.
  public private(set) var lastError: TesseraError?

  private var port = Handle.invalid
  private var nextKey: UInt64 = 1

  /// Nil when `file` is invalid or a private completion port cannot be made.
  /// In the latter case `file` has been closed again: construction consumes it.
  public init?(tessera: consuming LibTessera<G>, file: Handle) {
    guard file.isValid else { return nil }
    self.tessera = tessera
    self.file = file
    do throws(TesseraError) {
      port = try self.tessera.portCreate()
    } catch {
      lastError = error
      try? self.tessera.handleClose(file)
      return nil
    }
  }

  deinit { close() }

  /// Close the file and completion port. Close is idempotent and consumes
  /// close errors: after the handles are closed there is no operation left
  /// for the caller to act on.
  public func close() {
    if file.isValid {
      try? tessera.handleClose(file)
      file = .invalid
    }
    if port.isValid {
      try? tessera.handleClose(port)
      port = .invalid
    }
  }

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
  /// Operations never overlap, so a different key, split completion, kind or
  /// missing record is a backing failure rather than something to skip.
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
    guard count == 1, record.key == key, record.kind == .io, !record.hasMore else {
      internalFailure()
      return nil
    }
    if let error = record.error {
      lastError = error
      return nil
    }
    return record
  }

  /// Read exactly `bytes.count` bytes at `offset`; false for a short read,
  /// an invalid extent, a call refusal or an I/O error.
  public func read(at offset: Int, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard offset >= 0 else {
      lastError = TesseraError(.invalidArgument, subsystem: .libTessera)
      return false
    }
    if bytes.isEmpty { return true }
    guard file.isValid, port.isValid else {
      internalFailure()
      return false
    }
    var first = Buffer(bytes)
    return withUnsafePointer(to: &first) { one in
      let buffers = UnsafeBufferPointer(start: one, count: 1)
      do throws(TesseraError) {
        let key = takeKey()
        try tessera.fileReadAt(
          file, offset: UInt64(offset), buffers: buffers, port: port, key: key)
        guard let done = completion(for: key) else { return false }
        guard done.result0 == UInt64(bytes.count) else {
          internalFailure()
          return false
        }
        return true
      } catch {
        lastError = error
        return false
      }
    }
  }

  /// Write exactly `bytes.count` bytes at `offset`; false for a short write,
  /// an invalid extent, a call refusal or an I/O error. The write is not
  /// durable until `flush` answers true.
  public func write(at offset: Int, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard offset >= 0 else {
      lastError = TesseraError(.invalidArgument, subsystem: .libTessera)
      return false
    }
    if bytes.isEmpty { return true }
    guard file.isValid, port.isValid else {
      internalFailure()
      return false
    }
    var first = Buffer(bytes)
    return withUnsafePointer(to: &first) { one in
      let buffers = UnsafeBufferPointer(start: one, count: 1)
      do throws(TesseraError) {
        let key = takeKey()
        try tessera.fileWriteAt(
          file, offset: UInt64(offset), buffers: buffers, port: port, key: key)
        guard let done = completion(for: key) else { return false }
        guard done.result0 == UInt64(bytes.count) else {
          internalFailure()
          return false
        }
        return true
      } catch {
        lastError = error
        return false
      }
    }
  }

  /// Complete when the file's data and metadata are durable.
  public func flush() -> Bool {
    guard file.isValid, port.isValid else {
      internalFailure()
      return false
    }
    do throws(TesseraError) {
      let key = takeKey()
      try tessera.fileSync(file, options: .all, port: port, key: key)
      return completion(for: key) != nil
    } catch {
      lastError = error
      return false
    }
  }
}
