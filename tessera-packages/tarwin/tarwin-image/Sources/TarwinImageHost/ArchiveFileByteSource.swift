import Foundation
import KCore
import TarwinImageLink

/// A bounded buffered byte source over an immutable artifact file.
///
/// Archive inventory and digest passes read in ascending offset order, so one
/// 64 KiB window serves them without an artifact-sized allocation. A short or
/// failing read is recorded in `failed`; callers must refuse the artifact in
/// that state rather than reporting evidence over substitute bytes. The file
/// is an artifact input and is expected to remain stable for the proof, as
/// every `ByteSource` extent is.
public final class ArchiveFileByteSource: BulkByteSource {
  private static let windowBytes = 64 * 1024

  private let handle: FileHandle
  private let count: UInt64
  private var position: UInt64 = 0
  private var window: [UInt8] = []
  private var windowStart: UInt64 = 0

  /// Whether a read failed or reached end of file before the extent recorded
  /// when the source opened. Once set, every artifact proof using the source
  /// must be refused by the caller.
  public private(set) var failed = false

  private init(handle: FileHandle, count: UInt64) {
    self.handle = handle
    self.count = count
  }

  /// Open `path` as a bounded byte source, or return nil when the file or its
  /// extent cannot be read.
  public static func open(_ path: String) -> ArchiveFileByteSource? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    do {
      let count = try handle.seekToEnd()
      try handle.seek(toOffset: 0)
      return ArchiveFileByteSource(handle: handle, count: count)
    } catch {
      try? handle.close()
      return nil
    }
  }

  deinit {
    try? handle.close()
  }

  public func byteCount() -> UInt64 { count }

  /// Copy an authenticated member extent through bounded sequential reads.
  /// The result is the contiguous storage native-image ELF inspection needs;
  /// unlike the source itself it is not archive-sized unless that member is.
  /// A short read is the same artifact failure `byteAt` records rather than
  /// substitute evidence.
  public func bytesAt(_ offset: UInt64, count requested: Int) -> [UInt8]? {
    guard requested >= 0, offset <= count, UInt64(requested) <= count - offset else { return nil }
    do {
      try handle.seek(toOffset: offset)
      position = offset
      var bytes: [UInt8] = []
      bytes.reserveCapacity(requested)
      while bytes.count < requested {
        let wanted = min(Self.windowBytes, requested - bytes.count)
        let data = try handle.read(upToCount: wanted) ?? Data()
        guard !data.isEmpty else {
          failed = true
          return nil
        }
        bytes.append(contentsOf: data)
        position += UInt64(data.count)
      }
      return bytes
    } catch {
      failed = true
      return nil
    }
  }

  public func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < count)
    if offset >= windowStart, offset - windowStart < UInt64(window.count) {
      return window[Int(offset - windowStart)]
    }
    do {
      if offset != position {
        try handle.seek(toOffset: offset)
        position = offset
      }
      let wanted = min(UInt64(Self.windowBytes), count - offset)
      let data = try handle.read(upToCount: Int(wanted)) ?? Data()
      position += UInt64(data.count)
      window = [UInt8](data)
      windowStart = offset
      guard !window.isEmpty else {
        failed = true
        return 0
      }
      return window[0]
    } catch {
      window = []
      failed = true
      return 0
    }
  }
}
