#if canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Darwin)
  import Darwin
#endif
import TarwinPanic
import TarwinUpdate

// The host's files (decision PN-054): a train is a directory holding one
// file for each of its artifacts, and an export is a directory that
// receives one file for each artifact kept.

/// The file a train directory holds for an artifact.
public func trainFileName(_ artifact: TrainArtifact) -> String {
  switch artifact {
  case .manifest: return "manifest"
  case .signature: return "manifest.signature"
  case .bootSet: return "boot-set"
  case .bootSetSignature: return "boot-set.signature"
  case .delta: return "system.delta"
  }
}

/// The file an export directory receives for an artifact.
public func diagnosticFileName(_ artifact: DiagnosticArtifact) -> String {
  switch artifact {
  case .panicRecord: return "panic-record"
  case .kernelDump: return "kernel-dump"
  case .measurementLog: return "measurement-log"
  case .slotState: return "slot-state"
  case .recoveryLog: return "recovery-log"
  }
}

/// Trains kept as directories, one for each slot the host has a train for.
///
/// A file is opened when the device first asks for it and read where the
/// device asks: the host holds none of a train in memory. A slot without a
/// directory, and an artifact without a file, have no bytes; a file that
/// fails to read is "not now".
public final class TrainDirectories: HostTrainSource {
  private let directories: [String?]
  /// Open descriptors by slot and artifact; -1 not opened, -2 absent.
  private var descriptors: [Int32]
  /// Called after each read served: slot, artifact, the offset reached.
  public var progress: ((UInt8, TrainArtifact, UInt64) -> Void)?
  /// Bytes of trains handed to the device.
  public private(set) var bytesServed: UInt64 = 0

  private static var artifacts: Int { 5 }

  /// `a` and `b` are the directories of the trains for slot A and slot B;
  /// nil where the host has none.
  public init(a: String?, b: String?) {
    directories = [a, b]
    descriptors = [Int32](repeating: -1, count: 2 * TrainDirectories.artifacts)
  }

  deinit {
    for descriptor in descriptors where descriptor >= 0 { close(descriptor) }
  }

  public func read(
    _ artifact: TrainArtifact, slot: UInt8, at offset: UInt64,
    into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard slot < 2, let directory = directories[Int(slot)],
      Int(artifact.rawValue) < TrainDirectories.artifacts
    else { return 0 }
    let index = Int(slot) * TrainDirectories.artifacts + Int(artifact.rawValue)
    if descriptors[index] == -1 {
      let opened = open(directory + "/" + trainFileName(artifact), O_RDONLY)
      if opened < 0 {
        guard errno == ENOENT || errno == ENOTDIR else { return nil }
        descriptors[index] = -2
      } else {
        descriptors[index] = opened
      }
    }
    let descriptor = descriptors[index]
    guard descriptor >= 0 else { return 0 }
    guard offset <= UInt64(Int64.max) else { return 0 }
    var filled = 0
    while filled < buffer.count {
      let count = pread(
        descriptor, buffer.baseAddress.map { $0 + filled }, buffer.count - filled,
        off_t(offset) + off_t(filled))
      if count < 0 {
        if errno == EINTR { continue }
        return nil
      }
      if count == 0 { break }
      filled += count
    }
    bytesServed += UInt64(filled)
    progress?(slot, artifact, offset + UInt64(filled))
    return filled
  }
}

/// An export kept as files in one directory.
///
/// An artifact is written under a name ending ".partial" and takes its own
/// name only when it is kept, after its bytes are on stable storage; one
/// that is not kept leaves no file. A file an earlier export left under the
/// artifact's name stays until a new one replaces it.
public final class ExportDirectory: HostArtifactStore {
  private let directory: String
  private var descriptor: Int32 = -1

  /// Nil when `directory` is not a directory that can be written to.
  public init?(_ directory: String) {
    guard access(directory, W_OK | X_OK) == 0 else { return nil }
    var status = stat()
    guard stat(directory, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { return nil }
    self.directory = directory
  }

  deinit {
    if descriptor >= 0 { close(descriptor) }
  }

  private func path(_ artifact: DiagnosticArtifact, partial: Bool) -> String {
    directory + "/" + diagnosticFileName(artifact) + (partial ? ".partial" : "")
  }

  public func begin(_ artifact: DiagnosticArtifact, size: UInt64) -> Bool {
    if descriptor >= 0 { close(descriptor) }
    // Diagnostics name kernel addresses and boot state: the owner's alone.
    descriptor = open(path(artifact, partial: true), O_WRONLY | O_CREAT | O_TRUNC, 0o600)
    return descriptor >= 0
  }

  public func write(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard descriptor >= 0 else { return false }
    var written = 0
    while written < bytes.count {
      #if canImport(Glibc)
        let count = Glibc.write(descriptor, bytes.baseAddress.map { $0 + written }, bytes.count - written)
      #elseif canImport(Musl)
        let count = Musl.write(descriptor, bytes.baseAddress.map { $0 + written }, bytes.count - written)
      #else
        let count = Darwin.write(descriptor, bytes.baseAddress.map { $0 + written }, bytes.count - written)
      #endif
      if count < 0 {
        if errno == EINTR { continue }
        return false
      }
      written += count
    }
    return true
  }

  public func keep(_ artifact: DiagnosticArtifact) -> Bool {
    guard descriptor >= 0 else { return false }
    let synced = fsync(descriptor) == 0
    let closed = close(descriptor) == 0
    descriptor = -1
    guard synced, closed,
      rename(path(artifact, partial: true), path(artifact, partial: false)) == 0
    else {
      unlink(path(artifact, partial: true))
      return false
    }
    return true
  }

  public func discard(_ artifact: DiagnosticArtifact) {
    if descriptor >= 0 { close(descriptor) }
    descriptor = -1
    unlink(path(artifact, partial: true))
  }
}
