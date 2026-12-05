import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Bionic)
  import Bionic
#endif

/// Foundation-backed random-access access to one KwiftDB file.
///
/// Writers own their descriptors. Immutable readers keep the path and borrow
/// a descriptor from the shared pool for each read. The write-ahead log calls
/// `synchronize()` before acknowledging a batch; table writers sync once after
/// their final footer has been written.
internal final class StorageFile: @unchecked Sendable {
  private let url: URL
  private let handle: FileHandle?
  private let tableHandles: TableFileHandles?
  private let writable: Bool
  private var closed = false
  /// `FileHandle` keeps one file offset, so a positional read through it is
  /// really a seek followed by a read. Platforms without a positional read
  /// call use this narrow lock for that pair; POSIX reads use `pread`, which
  /// never moves the shared offset and therefore runs concurrently.
  /// Writers are serialized by the owning store. The table pool gives all
  /// reads sharing a physical descriptor the same fallback seek lock.
  private let readLock = NSLock()

  private init(
    url: URL, handle: FileHandle?, writable: Bool, tableHandles: TableFileHandles? = nil
  ) {
    self.url = url
    self.handle = handle
    self.writable = writable
    self.tableHandles = tableHandles
  }

  /// Creates a new empty file and opens it for updates.
  static func createNew(at url: URL) throws -> StorageFile {
    let fileManager = FileManager.default
    guard !fileManager.fileExists(atPath: url.path) else {
      throw KwiftDBError.io("file already exists: \(url.path)")
    }
    guard fileManager.createFile(atPath: url.path, contents: nil) else {
      throw KwiftDBError.io("could not create \(url.path)")
    }
    do {
      return StorageFile(url: url, handle: try FileHandle(forUpdating: url), writable: true)
    } catch {
      throw KwiftDBError.io("\(url.path): \(error)")
    }
  }

  /// Opens an existing file for appending and random-access writes.
  static func openForUpdating(at url: URL) throws -> StorageFile {
    do {
      return StorageFile(url: url, handle: try FileHandle(forUpdating: url), writable: true)
    } catch {
      throw KwiftDBError.io("\(url.path): \(error)")
    }
  }

  /// Checks that an immutable table can be read, without retaining its
  /// descriptor for the lifetime of the table.
  static func openForReading(at url: URL, pool: TableFileHandles = .shared) throws -> StorageFile {
    try pool.withReader(at: url) { _ in }
    return StorageFile(url: url, handle: nil, writable: false, tableHandles: pool)
  }

  /// Acquires the physical reader owned by one descriptor pool entry.
  static func openUncachedReader(at url: URL) throws -> StorageFile {
    do {
      return StorageFile(url: url, handle: try FileHandle(forReadingFrom: url), writable: false)
    } catch {
      throw KwiftDBError.io("\(url.path): \(error)")
    }
  }

  /// Appends bytes at the current file end and answers the starting offset.
  func append(_ data: Data) throws -> UInt64 {
    guard let handle, writable, !closed else { throw KwiftDBError.io("file is not open for writing") }
    do {
      return try Self.draining {
        let offset = try handle.seekToEnd()
        try handle.write(contentsOf: data)
        return offset
      }
    } catch {
      throw KwiftDBError.io("\(url.path): \(error)")
    }
  }

  /// Reads exactly `count` bytes beginning at `offset`.
  func read(at offset: UInt64, count: Int) throws -> Data {
    guard !closed else { throw KwiftDBError.io("file is closed") }
    guard count >= 0 else { throw KwiftDBError.io("negative read length") }
    guard count > 0 else { return Data() }
    if let tableHandles {
      return try tableHandles.withReader(at: url) { try $0.read(at: offset, count: count) }
    }
    guard let handle else { throw KwiftDBError.io("file has no reader") }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Bionic)
      return try positionalRead(handle, at: offset, count: count)
    #else
      return try lockedRead(handle, at: offset, count: count)
    #endif
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Bionic)
    /// Reads without touching the borrowed file handle's shared offset.
    private func positionalRead(_ handle: FileHandle, at offset: UInt64, count: Int) throws -> Data {
      guard let position = off_t(exactly: offset),
            UInt64(count) <= UInt64(off_t.max) - UInt64(position) + 1
      else {
        throw KwiftDBError.io("read range is outside this platform's file offsets")
      }

      var data = Data(count: count)
      var read = 0
      var failure: Int32?
      data.withUnsafeMutableBytes { buffer in
        guard let base = buffer.baseAddress else {
          failure = EFAULT
          return
        }
        while read < count {
          let result = Self.pread(
            handle.fileDescriptor,
            base.advanced(by: read),
            count - read,
            position + off_t(read)
          )
          if result > 0 {
            read += result
          } else if result == 0 {
            break
          } else if errno != EINTR {
            failure = errno
            break
          }
        }
      }
      if let code = failure {
        throw KwiftDBError.io("\(url.path): positional read failed with errno \(code)")
      }
      guard read == count else { throw KwiftDBError.corruptStorage("truncated file read") }
      return data
    }

    /// One positional read through the process C library. Interruption is
    /// retried by the caller; partial reads are normal file behavior and are
    /// completed by the same loop.
    private static func pread(
      _ descriptor: Int32,
      _ buffer: UnsafeMutableRawPointer,
      _ count: Int,
      _ offset: off_t
    ) -> Int {
      #if canImport(Darwin)
        return Darwin.pread(descriptor, buffer, count, offset)
      #elseif canImport(Glibc)
        return Glibc.pread(descriptor, buffer, count, offset)
      #elseif canImport(Musl)
        return Musl.pread(descriptor, buffer, count, offset)
      #elseif canImport(Bionic)
        return Bionic.pread(descriptor, buffer, count, offset)
      #endif
    }
  #else
    /// Reads through `FileHandle` where no positional file-descriptor call is
    /// part of the platform's portable surface. The lock keeps the seek and
    /// read indivisible; this path is correctness-first for Windows and WASI.
    private func lockedRead(_ handle: FileHandle, at offset: UInt64, count: Int) throws -> Data {
      readLock.lock()
      defer { readLock.unlock() }
      do {
        try handle.seek(toOffset: offset)
        let data = try Self.draining { try handle.read(upToCount: count) } ?? Data()
        guard data.count == count else { throw KwiftDBError.corruptStorage("truncated file read") }
        return data
      } catch let error as KwiftDBError {
        throw error
      } catch {
        throw KwiftDBError.io("\(url.path): \(error)")
      }
    }
  #endif

  /// Runs `body` in its own autorelease pool where Foundation hands file
  /// reads and writes autoreleased objects (Darwin). A scan or compaction reads
  /// thousands of blocks inside one actor job, whose pool otherwise drains
  /// only when the job ends, so every block read would stay resident until
  /// then. The returned `Data` keeps its bytes alive on its own.
  private static func draining<Result>(_ body: () throws -> Result) rethrows -> Result {
    #if canImport(ObjectiveC)
    try autoreleasepool(invoking: body)
    #else
    try body()
    #endif
  }

  /// Reads the entire file. Used for the small manifest and recovery log.
  func readWhole() throws -> Data {
    guard !closed else { throw KwiftDBError.io("file is closed") }
    do { return try Data(contentsOf: url) }
    catch { throw KwiftDBError.io("\(url.path): \(error)") }
  }

  /// The current physical size of this file.
  func size() throws -> UInt64 {
    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      guard let size = attributes[.size] as? NSNumber else {
        throw KwiftDBError.io("file size is unavailable for \(url.path)")
      }
      return size.uint64Value
    } catch let error as KwiftDBError {
      throw error
    } catch {
      throw KwiftDBError.io("\(url.path): \(error)")
    }
  }

  /// Flushes file contents to stable storage.
  func synchronize() throws {
    guard let handle, writable, !closed else { throw KwiftDBError.io("file is not open for synchronization") }
    do { try handle.synchronize() }
    catch { throw KwiftDBError.io("\(url.path): \(error)") }
  }

  /// Removes bytes after `offset`, used to discard a torn unacknowledged log tail.
  func truncate(to offset: UInt64) throws {
    guard let handle, writable, !closed else { throw KwiftDBError.io("file is not open for truncation") }
    do {
      try handle.truncate(atOffset: offset)
      try handle.synchronize()
    } catch {
      throw KwiftDBError.io("\(url.path): \(error)")
    }
  }

  /// Closes this file handle exactly once.
  func close() throws {
    guard !closed else { return }
    closed = true
    if let tableHandles { try tableHandles.invalidate(url) }
    do { try handle?.close() }
    catch { throw KwiftDBError.io("\(url.path): \(error)") }
  }

  deinit {
    if !closed { try? handle?.close() }
  }
}
