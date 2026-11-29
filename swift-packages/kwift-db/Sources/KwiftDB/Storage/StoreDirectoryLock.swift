import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Holds exclusive use of one database directory.
/// The lock file is intentionally left in place after closing: removing it
/// could let another opener lock a new file while a waiter still holds the old one.
internal final class StoreDirectoryLock {
  /// Same-process openers. Linux's portable cross-process lock is an `fcntl`
  /// record lock, but record locks do not conflict inside their own process.
  /// The registry supplies that half while the operating-system lock covers
  /// other processes; it is keyed by the lock file itself, not by a spelling
  /// of the directory's path, so aliases cannot bypass it.
  private final class OpenDirectories: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: Set<String> = []

    func claim(_ key: String) -> Bool {
      lock.lock()
      defer { lock.unlock() }
      return keys.insert(key).inserted
    }

    func release(_ key: String) {
      lock.lock()
      keys.remove(key)
      lock.unlock()
    }
  }

  private static let openDirectories = OpenDirectories()
  private var directoryKey: String?
  private var descriptor: Int32?

  init(directory: URL) throws {
    let lockURL = directory.appendingPathComponent(".kwiftdb.lock", isDirectory: false)
    var openedDescriptor: Int32?
    #if canImport(Darwin)
      let descriptor = lockURL.path.withCString {
        Self.open($0, O_CREAT | O_RDWR | O_CLOEXEC | O_EXLOCK | O_NONBLOCK, mode_t(0o600))
      }
      guard descriptor >= 0 else {
        let code = errno
        if code == EWOULDBLOCK || code == EAGAIN {
          throw KwiftDBError.io("database directory is already open: \(directory.path)")
        }
        throw Self.failure("open", path: lockURL.path, code: code)
      }
      openedDescriptor = descriptor
    #elseif canImport(Glibc)
      let descriptor = lockURL.path.withCString {
        Self.open($0, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
      }
      guard descriptor >= 0 else {
        throw Self.failure("open", path: lockURL.path, code: errno)
      }
      guard Self.lock(descriptor, operation: LOCK_EX | LOCK_NB) == 0 else {
        let code = errno
        _ = Self.close(descriptor)
        if code == EWOULDBLOCK || code == EAGAIN {
          throw KwiftDBError.io("database directory is already open: \(directory.path)")
        }
        throw Self.failure("lock", path: lockURL.path, code: code)
      }
      openedDescriptor = descriptor
    #endif

    let directoryKey = Self.key(lockURL: lockURL, directory: directory)
    guard Self.openDirectories.claim(directoryKey) else {
      #if canImport(Darwin) || canImport(Glibc)
        if let openedDescriptor { _ = Self.close(openedDescriptor) }
      #endif
      throw KwiftDBError.io("database directory is already open: \(directory.path)")
    }
    self.directoryKey = directoryKey
    self.descriptor = openedDescriptor
  }

  func close() throws {
    if let directoryKey {
      self.directoryKey = nil
      Self.openDirectories.release(directoryKey)
    }
    guard let descriptor else { return }
    self.descriptor = nil
    #if canImport(Darwin)
      let closeResult = Self.close(descriptor)
      if closeResult != 0 { throw Self.failure("close", path: "database directory lock", code: errno) }
    #elseif canImport(Glibc)
      let unlockResult = Self.lock(descriptor, operation: LOCK_UN)
      let unlockError = unlockResult == 0 ? nil : errno
      let closeResult = Self.close(descriptor)
      let closeError = closeResult == 0 ? nil : errno
      if let code = unlockError ?? closeError {
        throw Self.failure("close", path: "database directory lock", code: code)
      }
    #endif
  }

  deinit { try? close() }

  /// The process-local identity of the lock file. File numbers keep aliased
  /// directory spellings together; the canonical path is the fallback for a
  /// file system that does not report them.
  private static func key(lockURL: URL, directory: URL) -> String {
    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: lockURL.path)
      if let device = attributes[.systemNumber] as? NSNumber,
         let file = attributes[.systemFileNumber] as? NSNumber {
        return "\(device):\(file)"
      }
    } catch {
      // The registry is process-local, so the canonical path remains a useful
      // identity when this file system cannot report file numbers.
    }
    return directory.resolvingSymlinksInPath().standardizedFileURL.path
  }

  #if canImport(Darwin)
    private static func open(_ path: UnsafePointer<CChar>, _ flags: Int32, _ mode: mode_t) -> Int32 {
      Darwin.open(path, flags, mode)
    }

    private static func close(_ descriptor: Int32) -> Int32 { Darwin.close(descriptor) }

    private static func failure(_ operation: String, path: String, code: Int32) -> KwiftDBError {
      KwiftDBError.io("could not \(operation) \(path): \(String(cString: Darwin.strerror(code)))")
    }
  #elseif canImport(Glibc)
    private static func open(_ path: UnsafePointer<CChar>, _ flags: Int32, _ mode: mode_t) -> Int32 {
      Glibc.open(path, flags, mode)
    }

    private static func lock(_ descriptor: Int32, operation: Int32) -> Int32 {
      // `fcntl` record locks belong to the whole process, so a second opener
      // in the same process would not conflict with the first. `flock` locks
      // one open file description instead, which is the exclusion the store
      // documents and the behaviour `O_EXLOCK` has on Darwin. The C function
      // shares its name with the lock structure, so it is called unqualified.
      flock(descriptor, operation)
    }

    private static func close(_ descriptor: Int32) -> Int32 { Glibc.close(descriptor) }

    private static func failure(_ operation: String, path: String, code: Int32) -> KwiftDBError {
      KwiftDBError.io("could not \(operation) \(path): \(String(cString: Glibc.strerror(code)))")
    }
  #endif
}
