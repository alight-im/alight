import TRFS
import TarwinBlock
import TarwinBlockWire
import TarwinIPC

/// The kernel halves of one hardware queue's A.4 ring pair: the request
/// producer and the completion consumer. A restarted driver gets a fresh
/// pair; a reset or exhausted mapping is never reattached.
public struct TrfsBlockRings: ~Copyable {
  public var requests: RingEndpoint
  public var completions: RingEndpoint
  public init(requests: consuming RingEndpoint, completions: consuming RingEndpoint) {
    self.requests = requests
    self.completions = completions
  }
}

public enum TrfsBlockEvent: ~Copyable {
  /// The driver signalled the completion ring.
  case completion
  /// The old driver instance is quiesced, its queues and DMA are reset and a
  /// new instance is attached to these fresh rings.
  case restarted(TrfsBlockRings)
  /// The device is gone or its driver will not be restarted.
  case removed
}

/// What the device owner supplies to the kernel's own block client. Every
/// method is called with the channel serialized. Nothing here carries a key,
/// a CPU pointer to file-system memory or plaintext: the driver's whole view
/// of a transfer is the ring record plus the two DMA spans granted below.
public protocol TrfsBlockLink: ~Copyable {
  /// Map exactly `bytes` at `data` (device-writable only when the device
  /// fills it) and the 16-byte vector list at `list` (read-only) into the
  /// current driver's DMA domain. False means nothing was mapped.
  mutating func grant(data: UInt64, bytes: Int, deviceWrites: Bool, list: UInt64) -> Bool
  /// Revoke both spans and finish cache maintenance. Returns only once no
  /// device access to them occurred after this call or remains possible,
  /// whatever happened to the driver. It is a no-op for spans not granted.
  mutating func retire(data: UInt64, bytes: Int, list: UInt64)
  /// Wake the driver: a request was published while it was idle.
  mutating func notify(queue: UInt32)
  /// Sleep until one of the events. There is no timeout: an unresponsive
  /// driver is the device owner's to restart or remove, which ends the wait.
  mutating func wait(queue: UInt32) -> TrfsBlockEvent
  /// The driver broke the ring protocol (a malformed, duplicate, stale or
  /// unknown completion, or a corrupted cursor). The owner must quarantine
  /// it; a later `wait` then reports `restarted` or `removed`.
  mutating func fault(queue: UInt32)
  /// A section 27.3 block event of this device: a request that reached the
  /// driver or a completion accepted from it. The device owner forwards it
  /// to the device's hook point and trace ring; the default observes
  /// nothing.
  mutating func observe(_ event: BlockEvent)
}

extension TrfsBlockLink where Self: ~Copyable {
  public mutating func observe(_ event: BlockEvent) {}
}

/// The kernel file system's exclusive, serialized client of one block
/// device: scheduler, rings and the one pinned vector-list element it needs.
/// One command is outstanding at a time, which is what `TrfsMedia` asks for;
/// it is ordered, published, replayed across driver restarts and retired here.
public struct TrfsBlockChannel<Link: TrfsBlockLink & ~Copyable>: ~Copyable {
  public var scheduler: BlockQueue
  public var link: Link
  var rings: TrfsBlockRings
  let list: SectorPin

  /// `vectorList` is a kernel-owned pinned span holding one 16-byte vector
  /// element, disjoint from every data pin used with this channel.
  public init?(
    scheduler: consuming BlockQueue, rings: consuming TrfsBlockRings, link: consuming Link,
    vectorList: SectorPin
  ) {
    guard vectorList.physical % 8 == 0, !scheduler.offline, scheduler.count == 0 else {
      return nil
    }
    self.scheduler = scheduler
    self.rings = rings
    self.link = link
    self.list = vectorList
  }

  public var limits: BlockLimits { scheduler.limits }
  public var removed: Bool { scheduler.offline }

  private func disjoint(_ data: UInt64, _ bytes: Int) -> Bool {
    guard bytes > 0, bytes <= Int(UInt32.max), UInt64(bytes - 1) <= UInt64.max - data else {
      return false
    }
    return data >= list.physical ? data - list.physical >= 16 : list.physical - data >= UInt64(bytes)
  }

  /// Run one command to its terminal status. For a data command the span is
  /// granted first and always retired before this returns. Nil means the
  /// command was refused before any device access.
  public mutating func run(_ command: BlockCommand, data: UInt64 = 0, bytes: Int = 0)
    -> BlockStatus?
  {
    let transfers = command.op == .read || command.op == .write || command.op == .fua
      || command.op == .atomic
    var payload = BlockPayload()
    if transfers {
      let (expected, overflow) = command.blocks.multipliedReportingOverflow(
        by: UInt64(limits.blockBytes))
      guard !overflow, disjoint(data, bytes), UInt64(bytes) == expected, scheduler.count == 0
      else { return nil }
      list.bytes.storeBytes(of: data.littleEndian, toByteOffset: 0, as: UInt64.self)
      list.bytes.storeBytes(of: UInt32(bytes).littleEndian, toByteOffset: 8, as: UInt32.self)
      list.bytes.storeBytes(of: 0, toByteOffset: 12, as: UInt32.self)
      payload = BlockPayload(list: list.physical, vectors: 1)
      guard
        link.grant(
          data: data, bytes: bytes, deviceWrites: command.op == .read, list: list.physical)
      else { return nil }
    } else if scheduler.count != 0 {
      return nil
    }
    let id = scheduler.enqueue(command)
    guard id != 0 else {
      if transfers { link.retire(data: data, bytes: bytes, list: list.physical) }
      return nil
    }
    var status: BlockStatus?
    var record = RingRecord()
    while status == nil {
      var raised: BlockEvent?
      let published = scheduler.publish(
        queue: command.queue, payload: { issued, _ in issued == id ? payload : nil },
        ring: &rings.requests, events: { raised = $0 })
      if let raised { link.observe(raised) }
      switch published {
      case .ring(.transferred(let idle)):
        if idle { link.notify(queue: command.queue) }
      case .idle, .ring(.wait):
        break
      case .invalid, .ring:
        link.fault(queue: command.queue)
      }
      switch link.wait(queue: command.queue) {
      case .completion:
        drain: while status == nil {
          switch rings.completions.pop(into: &record) {
          case .transferred:
            var seen: BlockStatus?
            var finished: BlockEvent?
            let known = scheduler.finish(
              queue: command.queue, record: record, events: { finished = $0 }
            ) { done, result in
              if done == id { seen = result }
            }
            if let finished { link.observe(finished) }
            if !known {
              link.fault(queue: command.queue)
              break drain
            }
            status = seen
          case .wait:
            break drain
          default:
            link.fault(queue: command.queue)
            break drain
          }
        }
      case .restarted(let fresh):
        rings = fresh
        // Grants die with the old DMA domain; the replay needs the new one.
        if transfers {
          link.retire(data: data, bytes: bytes, list: list.physical)
        }
        if !scheduler.restart()
          || (transfers
            && !link.grant(
              data: data, bytes: bytes, deviceWrites: command.op == .read, list: list.physical))
        {
          scheduler.removeDevice { _ in }
          status = .removed
        }
      case .removed:
        scheduler.removeDevice { _ in }
        status = .removed
      }
    }
    if transfers { link.retire(data: data, bytes: bytes, list: list.physical) }
    return status
  }
}
