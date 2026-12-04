import TRFS
import TRFSBlock
import TarwinBlock
import TarwinBlockWire
import Synchronization
import TarwinIPC

// A concrete instantiation of the kernel volume's whole block path, so the
// no-allocation rule is checked on specialized code, not on generic bodies.
// The link's hooks are the device owner's; here they are external symbols.

@_extern(c, "profile_grant") func profileGrant(_: UInt64, _: Int, _: Bool, _: UInt64) -> Bool
@_extern(c, "profile_retire") func profileRetire(_: UInt64, _: Int, _: UInt64)
@_extern(c, "profile_notify") func profileNotify(_: UInt32)
@_extern(c, "profile_wait") func profileWait(_: UInt32) -> UInt32
@_extern(c, "profile_fault") func profileFault(_: UInt32)
@_extern(c, "profile_thread_qos") func profileThreadQos() -> UInt8
@_extern(c, "profile_io_ceiling") func profileIoCeiling() -> UInt8

struct ProfileLink: TrfsBlockLink, ~Copyable {
  var spare: TrfsBlockRings?
  mutating func grant(data: UInt64, bytes: Int, deviceWrites: Bool, list: UInt64) -> Bool {
    profileGrant(data, bytes, deviceWrites, list)
  }
  mutating func retire(data: UInt64, bytes: Int, list: UInt64) { profileRetire(data, bytes, list) }
  mutating func notify(queue: UInt32) { profileNotify(queue) }
  mutating func wait(queue: UInt32) -> TrfsBlockEvent {
    switch profileWait(queue) {
    case 0: return .completion
    case 1:
      if let rings = spare.take() { return .restarted(rings) }
      return .removed
    default: return .removed
    }
  }
  mutating func fault(queue: UInt32) { profileFault(queue) }
  mutating func issuer() -> IoQos? {
    IoQos(threadQos: profileThreadQos(), ioCeiling: profileIoCeiling())
  }
}

typealias ProfileIO = TrfsBlockIO<ProfileLink>

public func profileBlockVolume(
  channelMemory: UnsafeMutableRawPointer, cipher: UnsafeMutablePointer<TrfsAes256XtsCipher>,
  cachePhysical: UInt64, cache: UnsafeMutableRawPointer, stagePhysical: UInt64,
  stage: UnsafeMutableRawPointer, scratch: UnsafeMutableRawPointer,
  page: UnsafeMutableRawPointer, sealed: Bool
) -> Bool {
  let channel = channelMemory.assumingMemoryBound(to: TrfsBlockChannel<ProfileLink>.self)
  guard let partition = TrfsPartitionIdentity(low: 1, high: 2),
    let io = ProfileIO(
      channel: channel, partition: partition, firstLBA: 0, lbaCount: 4096, qos: .interactive,
      queue: 0),
    let cachePin = SectorPin(physical: cachePhysical, bytes: .init(start: cache, count: 4096)),
    let stagePin = SectorPin(physical: stagePhysical, bytes: .init(start: stage, count: 4096))
  else { return false }
  let space = UnsafeMutableRawBufferPointer(start: scratch, count: 4096)
  let bytes = UnsafeMutableRawBufferPointer(start: page, count: 4096)
  if sealed {
    guard
      let binding = TrfsVolumeCryptoBinding(
        partition: partition, keyEpoch: 1, keyObject: cipher.pointee.keyObject, blocks: io.blocks),
      let media = TrfsEncryptedMedia(
        io: io.at(.utility), cipher: cipher, privatePage: cachePin, ciphertext: stagePin,
        binding: binding),
      var volume = TrfsVolume(media: media, scratch: space), volume.mount(),
      let root = volume.snapshot
    else { return false }
    return volume.readPage(2, index: 0, in: root, into: bytes) != nil
      && volume.writePage(2, index: 0, bytes: .init(bytes)) && volume.flush()
  }
  guard let media = TrfsPlainBlockMedia(io: io, staging: stagePin),
    var volume = TrfsVolume(media: media, scratch: space), volume.mount(),
    let root = volume.snapshot
  else { return false }
  return volume.readPage(2, index: 0, in: root, into: bytes) != nil
    && volume.writePage(2, index: 0, bytes: .init(bytes)) && volume.flush()
}

public func profileBlockChannel(
  channelMemory: UnsafeMutableRawPointer, slots: UnsafeMutablePointer<BlockSlot>,
  ringWords: UnsafeRawPointer, wordCount: Int, listPhysical: UInt64,
  list: UnsafeMutableRawPointer, submissions: UnsafeMutablePointer<TrfsBlockSubmission>
) -> Bool {
  let words = UnsafeBufferPointer(
    start: ringWords.assumingMemoryBound(to: Atomic<UInt32>.self), count: wordCount)
  guard
    let limits = BlockLimits(
      capacity: 4096, blockBytes: 512, maxVectors: 1, flush: true, fua: false, discard: false,
      zero: false, readOnly: false),
    let scheduler = BlockQueue(
      limits: limits, queueCount: 1, pendingLimit: 4, depth: 4,
      slots: .init(start: slots, count: 4)),
    let requests = RingEndpoint(fresh: words, completion: false, producer: true),
    let completions = RingEndpoint(fresh: words, completion: true, producer: false),
    let pin = SectorPin(physical: listPhysical, bytes: .init(start: list, count: 64)),
    let channel = TrfsBlockChannel(
      scheduler: scheduler, rings: TrfsBlockRings(requests: requests, completions: completions),
      link: ProfileLink(spare: nil), vectorList: pin,
      submissions: .init(start: submissions, count: 4))
  else { return false }
  channelMemory.assumingMemoryBound(to: TrfsBlockChannel<ProfileLink>.self).initialize(to: channel)
  return true
}
