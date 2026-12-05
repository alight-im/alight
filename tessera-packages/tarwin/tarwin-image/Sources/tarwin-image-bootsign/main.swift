import Foundation
import KCore
import TarwinImageLink

// tarwin-image-bootsign message <archive> <chain> <message-out>
// tarwin-image-bootsign attach  <archive> <chain>
//                               <ed25519-signature> <mldsa65-signature> <envelope-out>
//
// Signs a boot-set archive made by `tarwin-image-compose` with the detached
// TSG1 envelope of decision BO-048, without ever holding a private key.
// `message` streams the BLAKE3-256 of the complete archive and writes the
// exact domain-separated transcript both algorithms sign; the key holder
// signs those bytes; `attach` verifies both values as the consumer's hybrid
// proof over the exact wire envelope against the chain leaf keys, refusing
// a signature no consumer could ever authenticate, then writes the detached
// envelope the archive travels beside. Both steps stream the same archive,
// so the message signed is the transcript of the archive the signature
// accompanies.
//
// `chain` is the certificate chain document verifiers read from the
// envelope. Chain enrollment, revocation admission and signer-class policy
// remain the installation's separate release decisions.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-image-bootsign: \(message)\n".utf8))
  exit(1)
}

func read(_ path: String) -> [UInt8] {
  guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
  return [UInt8](data)
}

func write(_ bytes: [UInt8], _ path: String) {
  do { try Data(bytes).write(to: URL(fileURLWithPath: path), options: .atomic) } catch {
    fail("cannot write \(path)")
  }
}

// A bounded buffered byte source over the immutable archive file. BLAKE3
// reads in ascending offset order; one 64 KiB window therefore serves the
// whole digest pass without an archive-sized allocation. A short or failing
// read is recorded and makes the caller refuse the transcript rather than
// signing bytes the file did not contain.
private final class BootSetArchiveFile: ByteSource {
  private static let windowBytes = 64 * 1024

  private let handle: FileHandle
  private let count: UInt64
  private var position: UInt64 = 0
  private var window: [UInt8] = []
  private var windowStart: UInt64 = 0
  private(set) var failed = false

  private init(handle: FileHandle, count: UInt64) {
    self.handle = handle
    self.count = count
  }

  static func open(_ path: String) -> BootSetArchiveFile? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    do {
      let count = try handle.seekToEnd()
      try handle.seek(toFileOffset: 0)
      return BootSetArchiveFile(handle: handle, count: count)
    } catch {
      try? handle.close()
      return nil
    }
  }

  deinit {
    try? handle.close()
  }

  func byteCount() -> UInt64 { count }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < count)
    if offset >= windowStart, offset - windowStart < UInt64(window.count) {
      return window[Int(offset - windowStart)]
    }
    do {
      if offset != position {
        try handle.seek(toFileOffset: offset)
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

let arguments = Array(CommandLine.arguments.dropFirst())
guard let mode = arguments.first, (mode == "message" && arguments.count == 4)
    || (mode == "attach" && arguments.count == 6)
else {
  fail(
    "usage: tarwin-image-bootsign message <archive> <chain> <message-out> | "
      + "attach <archive> <chain> <ed25519-sig> <mldsa65-sig> <envelope-out>")
}
guard let archive = BootSetArchiveFile.open(arguments[1]) else {
  fail("cannot read \(arguments[1])")
}
let prepared: PreparedBootSetSignature
do {
  prepared = try prepareBootSetDetachedSignature(
    archive: archive, chain: read(arguments[2]))
} catch {
  fail("\(arguments[1]): \(error)")
}
guard !archive.failed else { fail("cannot read \(arguments[1])") }
if mode == "message" {
  write(prepared.message, arguments[3])
} else {
  do {
    write(
      try completeBootSetDetachedSignature(
        prepared, ed25519: read(arguments[3]), mldsa65: read(arguments[4])), arguments[5])
  } catch {
    fail("\(error)")
  }
}
