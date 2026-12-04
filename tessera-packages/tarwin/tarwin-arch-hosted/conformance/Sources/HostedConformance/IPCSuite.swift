import Synchronization
import TarwinArchHostedMachine
import TarwinIPC

// The Objects and IPC suite's ring case (Tarwin.md section 34.1, first row;
// Appendix A.4). It drives TarwinIPC's production ring endpoint over shared
// atomic memory on a virtual CPU: ordering and payload integrity, capacity,
// idle-notification edges, wrong-side refusal, captured geometry and the
// permanent failure a hostile peer's impossible cursor causes.

/// One pinned shared ring mapping. The kernel pins a Memory object for a
/// ring pair; hosted conformance pins host memory in the same shape instead.
private final class HostedRingMemory: @unchecked Sendable {
  let raw: UnsafeMutableRawPointer
  let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
  var view: UnsafeBufferPointer<Atomic<UInt32>> { UnsafeBufferPointer(cells) }

  init(stride: Int, count: UInt32 = 64) {
    let bytes = Int(RingFormat.records) + 2 * Int(count) * stride
    raw = .allocate(byteCount: bytes, alignment: 4096)
    cells = UnsafeMutableBufferPointer(
      start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: bytes / 4), count: bytes / 4)
    for index in cells.indices { cells.initializeElement(at: index, to: Atomic(0)) }
    cells[0].store(RingFormat.magic, ordering: .relaxed)
    cells[1].store(UInt32(RingFormat.version), ordering: .relaxed)
    cells[2].store(count, ordering: .relaxed)
    cells[3].store(UInt32(stride), ordering: .relaxed)
  }

  deinit {
    cells.deinitialize()
    raw.deallocate()
  }
}

func ipcEvidence(
  _ rows: inout [String], _ failures: inout [String], behavior: String, passed: Bool,
  detail: String, family: String = "ring-behavior"
) {
  rows.append("\(family)\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
  if !passed { failures.append("\(behavior):\(detail)") }
}

/// Exercise one stride's data path end to end. The exact sequence is the
/// ring contract: an empty consumer declares itself idle, a producer fills
/// the fixed ring and then waits, the consumer receives every payload in
/// order, and notifications are requested only while the peer is idle.
private func ringStrideHolds(stride: Int) -> Bool {
  let memory = HostedRingMemory(stride: stride)
  defer { withExtendedLifetime(memory) {} }
  guard var producer = RingEndpoint(fresh: memory.view, completion: false, producer: true),
    var consumer = RingEndpoint(fresh: memory.view, completion: false, producer: false)
  else { return false }

  var record = RingRecord()
  guard consumer.pop(into: &record) == .wait else { return false }
  for index in 1...64 {
    record = RingRecord()
    record.words[0] = UInt32(index)
    record.words[stride / 4 - 1] = UInt32(index) ^ 0xa5a5_0000
    guard producer.push(record) == .transferred(notifyPeer: true) else { return false }
  }
  guard producer.push(record) == .wait else { return false }

  for index in 1...64 {
    guard consumer.pop(into: &record) == .transferred(notifyPeer: true) else { return false }
    guard record.words[0] == UInt32(index),
      record.words[stride / 4 - 1] == UInt32(index) ^ 0xa5a5_0000
    else { return false }
  }

  record = RingRecord()
  record.words[0] = 65
  guard producer.push(record) == .transferred(notifyPeer: false),
    consumer.pop(into: &record) == .transferred(notifyPeer: false), record.words[0] == 65
  else { return false }
  return consumer.pop(into: &record) == .wait
}

/// A ring endpoint binds to the side it was attached as; cross-use is a
/// contract violation, never a transfer.
private func ringWrongSideRefused() -> Bool {
  let memory = HostedRingMemory(stride: 64)
  defer { withExtendedLifetime(memory) {} }
  guard var producer = RingEndpoint(fresh: memory.view, completion: false, producer: true),
    var consumer = RingEndpoint(fresh: memory.view, completion: false, producer: false)
  else { return false }
  var record = RingRecord()
  return consumer.push(record) == .wrongSide && producer.pop(into: &record) == .wrongSide
}

/// An impossible producer cursor is a hostile peer. The endpoint fails
/// closed and stays failed even when shared memory later looks plausible.
private func ringInvalidPeerIsPermanent() -> Bool {
  let memory = HostedRingMemory(stride: 64)
  defer { withExtendedLifetime(memory) {} }
  guard var consumer = RingEndpoint(fresh: memory.view, completion: false, producer: false)
  else { return false }
  var record = RingRecord()
  memory.cells[Int(RingFormat.requestProducer / 4)].store(65, ordering: .releasing)
  guard consumer.pop(into: &record) == .invalidPeer else { return false }
  memory.cells[Int(RingFormat.requestProducer / 4)].store(1, ordering: .releasing)
  return consumer.pop(into: &record) == .invalidPeer
}

/// Geometry is captured once at attach. Changing shared header bytes later
/// must neither resize the live ring nor make storage overlap; before attach
/// malformed geometry is refused outright.
private func ringGeometryValidationHolds() -> Bool {
  let invalid = HostedRingMemory(stride: 64, count: 32)
  defer { withExtendedLifetime(invalid) {} }
  guard RingEndpoint(fresh: invalid.view, completion: false, producer: true) == nil else {
    return false
  }

  let memory = HostedRingMemory(stride: 64)
  defer { withExtendedLifetime(memory) {} }
  guard var producer = RingEndpoint(fresh: memory.view, completion: false, producer: true),
    var consumer = RingEndpoint(fresh: memory.view, completion: false, producer: false)
  else { return false }
  memory.cells[2].store(65_536, ordering: .releasing)
  memory.cells[3].store(128, ordering: .releasing)
  var record = RingRecord()
  record.words[0] = 99
  guard producer.push(record) == .transferred(notifyPeer: false),
    consumer.pop(into: &record) == .transferred(notifyPeer: false), record.words[0] == 99
  else { return false }
  return true
}

/// `objects.ring-semantics`: fixed-size shared-ring ordering, capacity,
/// payload integrity, notifications, wrong-side refusal and hostile-peer
/// failure, all through the production endpoint on a virtual CPU.
func makeRingSemanticsCase() -> HostedCase {
  HostedCase(
    key: "objects.ring-semantics", suite: HostedSuiteName.objectsIPC,
    title: "ring ordering, capacity, notifications and hostile-peer failure"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      for stride in [64, 128] {
        ipcEvidence(
          &rows, &failures, behavior: "stride-\(stride)-ordered-capacity-notifications",
          passed: ringStrideHolds(stride: stride),
          detail: "payload, capacity or notification edge wrong")
      }
      ipcEvidence(
        &rows, &failures, behavior: "wrong-side-refused", passed: ringWrongSideRefused(),
        detail: "cross-side operation transferred")
      ipcEvidence(
        &rows, &failures, behavior: "hostile-cursor-fails-closed",
        passed: ringInvalidPeerIsPermanent(), detail: "impossible peer cursor not permanent")
      ipcEvidence(
        &rows, &failures, behavior: "geometry-validated-and-captured",
        passed: ringGeometryValidationHolds(), detail: "header mutation changed live geometry")
      if failures.isEmpty {
        return .passed("both ring strides preserved order, capacity, notification and failure edges", rows: rows)
      }
      return .failed(failures.joined(separator: ","), rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}
