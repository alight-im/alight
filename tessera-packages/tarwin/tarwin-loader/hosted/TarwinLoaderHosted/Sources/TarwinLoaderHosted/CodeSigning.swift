import Foundation
import TarwinLoader
import TarwinLoaderProtected
import TarwinMMHosted
import TarwinSecurity
import TarwinSecurityHosted

/// The kernel's protected code-signing records and the train the running
/// system established, as a loader uses them (Tarwin.md sections 7.2, 25.2
/// and 25.3). A loader made with one publishes executable bytes of an image
/// only out of frames `HostedProtectedData.pageIn` prepared.
public struct HostedCodeSigning {
  public let records: HostedProtectedData
  public let train: UInt32

  public init(records: HostedProtectedData, train: UInt32) {
    self.records = records
    self.train = train
  }
}

/// What the loader keeps of an authorized image to verify its code pages
/// (section 25.3 rule 2): the chaining values of the BLAKE3 tree over the
/// bytes that were authorized, and each executable segment's place in it.
struct HostedCodePages {
  let nodes: [BlakeCv]
  let segments: [NativeExecutableSegment]

  /// Nil when the image's build identifier is not the digest of `file`, or
  /// an executable segment is not made of whole signed pages.
  init?(file: UnsafeRawBufferPointer, layout: InspectedImage) {
    guard let capacity = NativePageIndex.capacity(fileBytes: file.count) else { return nil }
    let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    var nodes = [BlakeCv](repeating: zero, count: capacity)
    guard let index = nodes.withUnsafeMutableBufferPointer({
      NativePageIndex(file: file, image: layout, storage: $0)
    }) else { return nil }
    var segments: [NativeExecutableSegment] = []
    let headers = layout.programHeaders
    for h in stride(from: headers.lowerBound, to: headers.upperBound, by: 56) {
      let type = UInt32(littleEndian: file.loadUnaligned(fromByteOffset: h, as: UInt32.self))
      let flags = UInt32(littleEndian: file.loadUnaligned(fromByteOffset: h + 4, as: UInt32.self))
      guard type == 1, flags & 1 != 0 else { continue }
      guard let segment = NativeExecutableSegment(
        file: file, image: layout, programHeader: h, index: index),
        segment.pageSize == hostedPageSize
      else { return nil }
      segments.append(segment)
    }
    guard !segments.isEmpty else { return nil }
    self.nodes = nodes
    self.segments = segments
  }
}

/// One loaded image instance: its protected record and the code the record
/// let in. It lives from the first load that pages the image in until the
/// last loader holding it closes.
final class HostedCodeInstance {
  let records: HostedProtectedData
  let reference: CodeSigningReference
  let identity: CodeSigningIdentity
  /// Verified bytes of each executable segment, by the segment's address.
  var code: [UInt64: Data] = [:]
  let key: HostedCodeInstanceKey
  var holders = 1

  init(
    records: HostedProtectedData, reference: CodeSigningReference,
    identity: CodeSigningIdentity, key: HostedCodeInstanceKey
  ) {
    self.records = records
    self.reference = reference
    self.identity = identity
    self.key = key
  }

  var executable: Bool { records.permitsExecution(reference, identity: identity) }
}

struct HostedCodeInstanceKey: Hashable {
  let image: SHA256.Digest
  let train: UInt32
  let records: ObjectIdentifier
}

/// The image instances a cache shares between the tasks of one kernel.
struct HostedCodeInstances {
  private var live: [HostedCodeInstanceKey: HostedCodeInstance] = [:]
  /// Instances nothing maps any more whose record a thread that executes for
  /// no CPU could not clear. Cleared by the next load or close on a CPU.
  private var retired: [HostedCodeInstance] = []

  var count: Int { live.count }
  var retiredCount: Int { retired.count }

  /// The cached instance under `key` when its record still says it is
  /// executable, held for the caller until `release`. An instance marked
  /// invalid stays with the loaders that hold it; a reload is another
  /// instance (section 25.3 rule 2).
  mutating func cached(_ key: HostedCodeInstanceKey) -> HostedCodeInstance? {
    settle()
    guard let instance = live[key], instance.executable else { return nil }
    instance.holders += 1
    return instance
  }

  /// Shares a freshly paged-in instance. When another CPU paged the same
  /// image in meanwhile, that one is kept and `fresh` is given up.
  mutating func adopt(_ fresh: HostedCodeInstance) -> HostedCodeInstance {
    if let instance = cached(fresh.key) {
      retire(fresh)
      return instance
    }
    live[fresh.key] = fresh
    return fresh
  }

  /// Gives up an instance nothing maps and no cache entry names.
  mutating func retire(_ instance: HostedCodeInstance) {
    instance.holders = 0
    retired.append(instance)
    settle()
  }

  mutating func release(_ instance: HostedCodeInstance) {
    instance.holders -= 1
    if instance.holders == 0 {
      if live[instance.key] === instance { live[instance.key] = nil }
      retired.append(instance)
    }
    settle()
  }

  /// Clears the records of instances nothing maps. A store the gate could
  /// not make leaves the instance for a later call.
  private mutating func settle() {
    guard !retired.isEmpty else { return }
    retired.removeAll { instance in
      switch instance.records.unload(instance.reference) {
      case .written: return true
      default: return instance.records.record(of: instance.reference) == nil
      }
    }
  }

  /// Names `image` in the protected records, marks it executable and pages
  /// every code page in through them. Takes no lock of the cache, so images
  /// are verified on several CPUs at once. An instance that was named but
  /// did not page in is handed to `abandon`.
  static func pageIn(
    _ image: HostedVerifiedImage, _ signing: HostedCodeSigning, _ key: HostedCodeInstanceKey,
    abandon retire: (HostedCodeInstance) -> Void
  ) throws -> HostedCodeInstance {
    let records = signing.records
    let file = image.file
    return try file.withUnsafeBytes { bytes -> HostedCodeInstance in
      guard let pages = image.codePages, let first = pages.segments.first else {
        throw HostedImageError.notSigned
      }
      let segments = pages.segments
      let nodes = pages.nodes

      let reference: CodeSigningReference
      switch records.nameImage(first, train: signing.train) {
      case .named(let named): reference = named
      case .invalidImage: throw HostedImageError.notSigned
      case .full, .refused: throw HostedImageError.codeSigningUnavailable
      }
      let instance = HostedCodeInstance(
        records: records, reference: reference, identity: first.codeSigningIdentity, key: key)
      func abandon(_ error: HostedImageError) -> HostedImageError {
        retire(instance)
        return error
      }
      // The caller staged the image's relocated data read-only before
      // asking for the instance (section 7.2 step 3).
      guard records.markExecutable(reference) == .written else {
        throw abandon(.codeSigningUnavailable)
      }

      let page = Int(hostedPageSize)
      var frame = [UInt8](repeating: 0, count: page)
      var proof = [UInt8](repeating: 0, count: 16 * 64 * 32)
      for segment in segments {
        var verified = Data(capacity: Int(segment.fileBytes))
        for pageRVA in stride(from: segment.rva, to: segment.rva + segment.fileBytes, by: page) {
          guard let offset = segment.fileOffset(pageRVA: pageRVA),
            offset <= UInt64(bytes.count), UInt64(bytes.count) - offset >= UInt64(page),
            let proofCount = nodes.withUnsafeBufferPointer({ nodes in
              proof.withUnsafeMutableBytes {
                segment.witnesses(pageRVA: pageRVA, nodes: nodes, into: $0)
              }
            })
          else { throw abandon(.notSigned) }
          frame.withUnsafeMutableBytes {
            $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[Int(offset)..<Int(offset) + page]))
          }
          let result = frame.withUnsafeMutableBufferPointer { frame in
            proof.withUnsafeBufferPointer { proof in
              records.pageIn(
                segment, image: reference, pageRVA: pageRVA, frame: frame,
                witnesses: UnsafeBufferPointer(rebasing: proof[..<proofCount]))
            }
          }
          switch result {
          case .prepared:
            verified.append(contentsOf: frame[..<min(page, Int(segment.rva + segment.fileBytes - pageRVA))])
          case .invalidated, .invalidatedUnrecorded:
            throw abandon(.codeSignatureInvalid)
          case .notExecutable:
            throw abandon(.codeSigningUnavailable)
          }
        }
        instance.code[segment.rva] = verified
      }
      return instance
    }
  }
}
