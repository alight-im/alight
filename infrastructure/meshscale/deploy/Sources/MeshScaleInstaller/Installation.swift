import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Publish only after every input and destination has passed preflight.
/// Each new inode is prepared beside its destination and renamed atomically.
struct Installation {
  let products: URL
  let root: URL

  private func existing(_ url: URL) throws -> stat? {
    var info = stat()
    if lstat(url.path, &info) == 0 { return info }
    guard errno == ENOENT else { throw Failure("Cannot inspect \(url.path).") }
    return nil
  }

  func hasManagementSettings() throws -> Bool {
    guard let info = try existing(root.appendingPathComponent(Plan.managementFile)) else { return false }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_mode & 0o022 == 0,
          info.st_size > 0 else { throw Failure("Unsafe or empty management.env.") }
    return true
  }

  private func prepareDirectory(_ directory: URL) throws {
    guard directory.path != root.path else { return }
    guard directory.pathComponents.starts(with: root.pathComponents) else { throw Failure("Invalid service path.") }
    try prepareDirectory(directory.deletingLastPathComponent())
    if try existing(directory) == nil {
      guard mkdir(directory.path, 0o755) == 0 else { throw Failure("Cannot create \(directory.path).") }
    }
    guard let info = try existing(directory), info.st_mode & S_IFMT == S_IFDIR,
          info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
      throw Failure("Refusing an untrusted service directory at \(directory.path).")
    }
  }

  private func binary(_ name: String, server: Bool) throws -> FileHandle {
    let source = products.appendingPathComponent(name)
    let fd = open(source.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw Failure("Missing release executable \(name).") }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_mode & 0o111 != 0, info.st_mode & 0o022 == 0,
          let header = try file.read(upToCount: 4) else { throw Failure("Invalid release executable \(name).") }
    let allowed: [[UInt8]] = server
      ? [[0x7f, 0x45, 0x4c, 0x46]]
      : [[0xcf, 0xfa, 0xed, 0xfe], [0xca, 0xfe, 0xba, 0xbe], [0xca, 0xfe, 0xba, 0xbf]]
    guard allowed.contains(Array(header)) else { throw Failure("Wrong binary format for \(name).") }
    try file.seek(toOffset: 0)
    return file
  }

  func apply(_ plan: Plan) throws {
    var staged: [(temporary: URL, destination: URL, exclusive: Bool)] = []
    do {
      for (path, content) in plan.entries {
        let target = root.appendingPathComponent(path)
        let parent = target.deletingLastPathComponent()
        try prepareDirectory(parent)
        if let info = try existing(target) {
          guard info.st_mode & S_IFMT == S_IFREG else { throw Failure("Unsafe destination \(target.path).") }
        }
        let temporary = parent.appendingPathComponent(".meshscale-\(UUID().uuidString)")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure("Cannot prepare \(path).") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let exclusive: Bool
        if case .initialize = content { exclusive = true } else { exclusive = false }
        staged.append((temporary, target, exclusive))
        let mode: mode_t
        switch content {
        case .product(let product):
          let source = try binary(product, server: plan.platform == .linux)
          while let chunk = try source.read(upToCount: 128 * 1024), !chunk.isEmpty {
            try file.write(contentsOf: chunk)
          }
          try source.close()
          mode = 0o755
        case .configuration(let data), .initialize(let data):
          try file.write(contentsOf: data)
          mode = exclusive ? 0o600 : 0o644
        }
        guard fchmod(fd, mode) == 0 else { throw Failure("Cannot secure \(path).") }
        try file.synchronize()
        try file.close()
      }
      for entry in staged {
        if entry.exclusive {
          guard link(entry.temporary.path, entry.destination.path) == 0, unlink(entry.temporary.path) == 0 else {
            throw Failure("Cannot create \(entry.destination.path) exclusively.")
          }
        } else if rename(entry.temporary.path, entry.destination.path) != 0 {
          throw Failure("Cannot publish \(entry.destination.path).")
        }
      }
    } catch {
      for entry in staged where unlink(entry.temporary.path) != 0 && errno != ENOENT {
        FileHandle.standardError.write(Data("Cannot remove \(entry.temporary.path).\n".utf8))
      }
      throw error
    }
  }
}
