import CLZFSE
import Foundation

#if canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Darwin)
  import Darwin
#endif

extension Lzfse {
  /// The LZFSE stream in the file `packed`, unpacked into the file
  /// `unpacked`; answers how many bytes it unpacked. Throws
  /// ``PackCompressionError/overLimit(_:)`` once the output would pass
  /// `limit`.
  ///
  /// Both files are mapped, and the pages already read and written are
  /// released every few megabytes: they stay in the files (and the page
  /// cache), never in this process's resident memory. An upload of hundreds
  /// of megabytes unpacks in about `stride` of memory.
  public static func decompress(
    file packed: URL, into unpacked: URL, upTo limit: Int, stride: Int = 4 << 20
  ) throws(PackCompressionError) -> Int {
    let input: MappedFile
    let output: MappedFile
    do {
      input = try MappedFile(reading: packed)
      output = try MappedFile(writing: unpacked, length: limit)
    } catch {
      throw .unavailable
    }
    defer {
      input.unmap()
      output.unmap()
    }
    guard input.length >= 4 else { throw .cutShort }
    guard let stream = cairn_lzfse_stream_create(input.base, input.length, output.base) else {
      throw .unavailable
    }
    defer { cairn_lzfse_stream_destroy(stream) }
    var target = 0
    var released = (input: 0, output: 0)
    while true {
      target = min(target + stride, limit)
      var written = 0
      var consumed = 0
      let status = cairn_lzfse_stream_decode(stream, target, &written, &consumed)
      // Back references re-read released output from the file.
      released.output = output.release(upTo: written, from: released.output)
      released.input = input.release(upTo: consumed, from: released.input)
      switch status {
      case cairn_lzfse_decoded:
        output.unmap()
        guard truncate(unpacked.path(percentEncoded: false), off_t(written)) == 0 else { throw .unavailable }
        return written
      case cairn_lzfse_needs_output:
        guard target < limit else { throw .overLimit(limit) }
      case cairn_lzfse_truncated: throw .cutShort
      case cairn_lzfse_trailing: throw .trailingData
      case cairn_lzfse_unavailable: throw .unavailable
      default: throw .damaged
      }
    }
  }
}

/// A file mapped shared into memory, whose pages can be released from this
/// process while staying in the file.
final class MappedFile {
  let base: UnsafeMutablePointer<UInt8>
  let length: Int
  private var mapped: Bool

  /// `url` mapped for reading.
  init(reading url: URL) throws {
    let descriptor = open(url.path(percentEncoded: false), O_RDONLY)
    guard descriptor >= 0 else { throw MappedFileError.open(errno) }
    defer { close(descriptor) }
    var status = stat()
    guard fstat(descriptor, &status) == 0 else { throw MappedFileError.open(errno) }
    length = Int(status.st_size)
    // A zero-length mapping is refused: map one page and read none of it.
    let pointer = mmap(nil, max(length, 1), PROT_READ, MAP_SHARED, descriptor, 0)
    guard let pointer, pointer != MAP_FAILED else { throw MappedFileError.map(errno) }
    base = pointer.assumingMemoryBound(to: UInt8.self)
    mapped = true
  }

  /// `url` created (or emptied) at `length` bytes, mapped for writing.
  init(writing url: URL, length: Int) throws {
    let descriptor = open(url.path(percentEncoded: false), O_RDWR | O_CREAT | O_TRUNC, 0o600)
    guard descriptor >= 0 else { throw MappedFileError.open(errno) }
    defer { close(descriptor) }
    guard ftruncate(descriptor, off_t(max(length, 1))) == 0 else { throw MappedFileError.open(errno) }
    self.length = length
    let pointer = mmap(nil, max(length, 1), PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0)
    guard let pointer, pointer != MAP_FAILED else { throw MappedFileError.map(errno) }
    base = pointer.assumingMemoryBound(to: UInt8.self)
    mapped = true
  }

  /// Releases the whole pages from `start` up to `end` from this process;
  /// answers where the next release starts.
  func release(upTo end: Int, from start: Int) -> Int {
    let page = Int(getpagesize())
    let from = start / page * page
    let to = end / page * page
    guard to > from else { return start }
    // Advisory: a failed release only leaves the pages resident.
    _ = madvise(UnsafeMutableRawPointer(base + from), to - from, MADV_DONTNEED)
    return to
  }

  func unmap() {
    guard mapped else { return }
    mapped = false
    _ = munmap(UnsafeMutableRawPointer(base), max(length, 1))
  }

  deinit { unmap() }
}

enum MappedFileError: Error {
  case open(Int32)
  case map(Int32)
}
