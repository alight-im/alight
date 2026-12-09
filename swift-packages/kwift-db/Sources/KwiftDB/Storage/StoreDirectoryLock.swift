import Foundation

#if !os(Windows) && !os(WASI)
import CKwiftDBFileLock
#endif

#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Bionic)
import Bionic
#endif

/// Holds exclusive use of one database directory.
/// The lock file is intentionally left in place after closing: removing it
/// could let another opener lock a new file while a waiter still holds the old one.
internal final class StoreDirectoryLock {
  /// Same-process openers. Some operating-system locks do not conflict inside
  /// their own process and WASI has no file locking, so the registry supplies
  /// that half uniformly while the operating-system lock covers other
  /// processes. It is keyed by the lock file itself, not by a spelling of the
  /// directory's path, so aliases cannot bypass it.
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
  #if os(Windows)
    private var handle: HANDLE?
  #elseif !os(WASI)
    private(set) var descriptor: Int32?
  #endif

  init(directory: URL) throws {
    let lockURL = directory.appendingPathComponent(".kwiftdb.lock", isDirectory: false)
    #if !os(Windows) && !os(WASI)
      var openedDescriptor: Int32?
    #endif
    #if os(Windows)
      // `LockFileEx` locks a byte range of one open file, which is the
      // exclusion the store documents and the behaviour `O_EXLOCK` has on
      // Darwin. Sharing modes stay open so a second process reaches the lock
      // and fails there rather than at the create.
      let handle = lockURL.withUnsafeFileSystemRepresentation { path -> HANDLE? in
        guard let path else { return nil }
        return String(cString: path).withCString(encodedAs: UTF16.self) {
          CreateFileW($0, DWORD(GENERIC_READ | GENERIC_WRITE),
                      DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                      nil, DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
      }
      guard let handle, handle != INVALID_HANDLE_VALUE else {
        throw Self.failure("open", path: lockURL.path, code: GetLastError())
      }
      var overlapped = OVERLAPPED()
      guard LockFileEx(handle, DWORD(LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY),
                       0, 1, 0, &overlapped) else {
        let code = GetLastError()
        CloseHandle(handle)
        if code == ERROR_LOCK_VIOLATION {
          throw KwiftDBError.io("database directory is already open: \(directory.path)")
        }
        throw Self.failure("lock", path: lockURL.path, code: code)
      }
    #elseif os(WASI)
      // WASI has no file locking and no second process sharing a file system
      // view in the same capability model; the in-process registry below is
      // the whole exclusion, and the host runtime owns durability and
      // instance isolation.
    #elseif canImport(Darwin)
      let descriptor = lockURL.path.withCString {
        Self.systemOpen($0, O_CREAT | O_RDWR | O_CLOEXEC | O_EXLOCK | O_NONBLOCK, mode_t(0o600))
      }
      guard descriptor >= 0 else {
        let code = errno
        if code == EWOULDBLOCK || code == EAGAIN {
          throw KwiftDBError.io("database directory is already open: \(directory.path)")
        }
        throw Self.failure("open", path: lockURL.path, code: code)
      }
      openedDescriptor = descriptor
    #else
      let descriptor = lockURL.path.withCString {
        Self.systemOpen($0, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
      }
      guard descriptor >= 0 else {
        throw Self.failure("open", path: lockURL.path, code: errno)
      }
      guard Self.lock(descriptor, operation: LOCK_EX | LOCK_NB) == 0 else {
        let code = errno
        _ = Self.systemClose(descriptor)
        if code == EWOULDBLOCK || code == EAGAIN {
          throw KwiftDBError.io("database directory is already open: \(directory.path)")
        }
        throw Self.failure("lock", path: lockURL.path, code: code)
      }
      openedDescriptor = descriptor
    #endif

    let directoryKey = Self.key(lockURL: lockURL, directory: directory)
    guard Self.openDirectories.claim(directoryKey) else {
      #if os(Windows)
        var overlapped = OVERLAPPED()
        UnlockFileEx(handle, 0, 1, 0, &overlapped)
        CloseHandle(handle)
      #elseif !os(WASI)
        if let openedDescriptor { _ = Self.systemClose(openedDescriptor) }
      #endif
      throw KwiftDBError.io("database directory is already open: \(directory.path)")
    }
    self.directoryKey = directoryKey
    #if os(Windows)
      self.handle = handle
    #elseif !os(WASI)
      self.descriptor = openedDescriptor
    #endif
  }

  func close() throws {
    if let directoryKey {
      self.directoryKey = nil
      Self.openDirectories.release(directoryKey)
    }
    #if os(Windows)
      guard let handle else { return }
      self.handle = nil
      var overlapped = OVERLAPPED()
      let unlockResult = UnlockFileEx(handle, 0, 1, 0, &overlapped)
      let unlockError: DWORD? = unlockResult ? nil : GetLastError()
      let closeResult = CloseHandle(handle)
      let closeError: DWORD? = closeResult ? nil : GetLastError()
      if let code = unlockError ?? closeError {
        throw Self.failure("close", path: "database directory lock", code: code)
      }
    #elseif os(WASI)
      // The registry release above is the whole close.
    #else
      guard let descriptor else { return }
      self.descriptor = nil
      // Unlocked before it is closed: closing releases the lock only once
      // every descriptor of this open file is closed, and a child process
      // being spawned holds a copy of each until its exec closes it (even
      // with close-on-exec). Closing alone left the directory locked for that
      // window, so a reopen in this process failed as "already open".
      let unlockResult = Self.lock(descriptor, operation: LOCK_UN)
      let unlockError = unlockResult == 0 ? nil : errno
      let closeResult = Self.systemClose(descriptor)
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

  #if os(Windows)
    private static func failure(_ operation: String, path: String, code: DWORD) -> KwiftDBError {
      KwiftDBError.io("could not \(operation) \(path): error \(code)")
    }
  #elseif !os(WASI)
    private static func systemOpen(_ path: UnsafePointer<CChar>, _ flags: Int32, _ mode: mode_t) -> Int32 {
      #if canImport(Darwin)
        Darwin.open(path, flags, mode)
      #elseif canImport(Glibc)
        Glibc.open(path, flags, mode)
      #elseif canImport(Musl)
        Musl.open(path, flags, mode)
      #elseif canImport(Bionic)
        Bionic.open(path, flags, mode)
      #endif
    }

    private static func systemClose(_ descriptor: Int32) -> Int32 {
      #if canImport(Darwin)
        Darwin.close(descriptor)
      #elseif canImport(Glibc)
        Glibc.close(descriptor)
      #elseif canImport(Musl)
        Musl.close(descriptor)
      #elseif canImport(Bionic)
        Bionic.close(descriptor)
      #endif
    }

    private static func lock(_ descriptor: Int32, operation: Int32) -> Int32 {
      // `fcntl` record locks belong to the whole process, so a second opener
      // in the same process would not conflict with the first. `flock` locks
      // one open file description instead, which is the exclusion the store
      // documents, and the lock `O_EXLOCK` takes on Darwin. It goes through C
      // everywhere: Darwin SDKs also declare a `struct flock`, which hides the
      // function from Swift.
      kwiftdb_file_lock(descriptor, operation)
    }

    private static func failure(_ operation: String, path: String, code: Int32) -> KwiftDBError {
      #if canImport(Darwin)
        KwiftDBError.io("could not \(operation) \(path): \(String(cString: Darwin.strerror(code)))")
      #elseif canImport(Glibc)
        KwiftDBError.io("could not \(operation) \(path): \(String(cString: Glibc.strerror(code)))")
      #elseif canImport(Musl)
        KwiftDBError.io("could not \(operation) \(path): \(String(cString: Musl.strerror(code)))")
      #elseif canImport(Bionic)
        KwiftDBError.io("could not \(operation) \(path): \(String(cString: Bionic.strerror(code)))")
      #endif
    }
  #endif
}

#if !os(Windows) && !os(WASI)
  extension Store {
    /// The descriptor holding this store's directory lock, for a test to
    /// share as a spawning child process does.
    var directoryLockDescriptor: Int32? { directoryLock.descriptor }
  }
#endif
