import TarwinKMetal
import XCTest

/// What a fence was signaled with, kept outside the queue that owns the
/// fence.
final class FenceLog {
  var values: [UInt64] = []
  var count = 0
  var last: UInt64 = 0
  /// The fence takes this many signals and refuses the rest.
  var accepts = Int.max
  var keep = true
}

struct LoggedFence: KMetalEventFence {
  let log: FenceLog
  mutating func signal(_ value: UInt64) -> Bool {
    guard log.count < log.accepts else { return false }
    log.count += 1
    log.last = value
    if log.keep { log.values.append(value) }
    return true
  }
}

private typealias Exported = KMetalExportedPresentation<ScriptedBackend, LoggedFence>

private func exported(
  _ backend: ScriptedBackend = ScriptedBackend(), from value: UInt64 = 0,
  log: FenceLog = FenceLog(),
  _ body: (
    inout KMetalPresentationQueue<Exported>, inout KMetalContext, inout KMetalTextureTable, FenceLog
  ) -> Void
) {
  var slots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 4)
  slots.withUnsafeMutableBufferPointer { slots in
    guard var textures = KMetalTextureTable(slots: slots),
      var context = KMetalContext(
        process: 5, adapter: 31, id: 44, epoch: 7, operations: KMetalOperation.render),
      var queue = KMetalPresentationQueue(
        context: context,
        exporting: Exported(base: backend, fence: LoggedFence(log: log), value: value))
    else { return XCTFail("queue rejected") }
    body(&queue, &context, &textures, log)
  }
}

/// A shared event exported as a fence (Tarwin.md section 22).
final class KMetalExportedEventTests: XCTestCase {
  func testOnlyTheExactCompletionAdvancesTheFence() {
    var backend = ScriptedBackend()
    backend.submissions = [.full]
    exported(backend) { queue, context, textures, log in
      // A full ring is not a submission, and a submission is not a
      // completion.
      XCTAssertEqual(
        queue.present(.clear(1), deadline: 9, now: 1, context: context, textures: &textures),
        .refused(.queueFull))
      guard
        case .submitted(let first) = queue.present(
          .clear(1), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .none)
      XCTAssertEqual(log.values, [])

      queue.withBackend { $0.withBase { $0.events = [.rendered(serial: first.serial)] } }
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .gpuCompleted(first, late: false))
      XCTAssertEqual(log.values, [first.signalValue])

      // The compositor's release is not on the timeline.
      queue.withBackend { $0.withBase { $0.events = [.released(serial: first.serial)] } }
      XCTAssertEqual(queue.poll(now: 3, textures: &textures), .released(first))
      XCTAssertEqual(log.values, [first.signalValue])

      guard
        case .submitted(let second) = queue.present(
          .clear(2), deadline: 9, now: 4, context: context, textures: &textures)
      else { return XCTFail() }
      queue.withBackend { $0.withBase { $0.events = [.rendered(serial: second.serial)] } }
      XCTAssertEqual(queue.poll(now: 5, textures: &textures), .gpuCompleted(second, late: false))
      XCTAssertEqual(log.values, [first.signalValue, second.signalValue])
      XCTAssertEqual(queue.event.value, log.last)
    }
  }

  func testTheEventStartsWhereTheFenceIs() {
    exported(from: 1 << 40) { queue, context, textures, log in
      XCTAssertEqual(queue.event.value, 1 << 40)
      guard
        case .submitted(let frame) = queue.present(
          .clear(1), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertGreaterThan(frame.signalValue, 1 << 40)
      queue.withBackend { $0.withBase { $0.events = [.rendered(serial: frame.serial)] } }
      _ = queue.poll(now: 2, textures: &textures)
      XCTAssertEqual(log.values, [frame.signalValue])
    }
  }

  func testEveryWayAFrameFailsStillAdvancesTheFence() {
    // The device reports the failure.
    exported { queue, context, textures, log in
      guard
        case .submitted(let frame) = queue.present(
          .clear(1), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      queue.withBackend { $0.withBase { $0.events = [.failed(serial: frame.serial)] } }
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .failed(frame))
      XCTAssertEqual(log.values, [frame.signalValue])
      XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .failed)
    }
    // The transport faults while submitting: whether the device saw the
    // command is unknown, so its point fails.
    var faulting = ScriptedBackend()
    faulting.submissions = [.fault]
    exported(faulting) { queue, context, textures, log in
      XCTAssertEqual(
        queue.present(.clear(1), deadline: 9, now: 1, context: context, textures: &textures),
        .refused(.queueLost))
      XCTAssertEqual(log.values, [queue.event.value])
      XCTAssertEqual(log.values.count, 1)
    }
    // The completion path is corrupt, and the epoch ends.
    for end in 0..<2 {
      exported { queue, context, textures, log in
        guard
          case .submitted(let frame) = queue.present(
            .clear(1), deadline: 9, now: 1, context: context, textures: &textures)
        else { return XCTFail() }
        if end == 0 {
          queue.withBackend { $0.withBase { $0.events = [.fault] } }
          XCTAssertEqual(queue.poll(now: 2, textures: &textures), .failed(frame))
        } else {
          XCTAssertEqual(queue.epochEnded(textures: &textures), .failed(frame))
        }
        XCTAssertEqual(log.values, [frame.signalValue])
      }
    }
    // A frame the GPU finished is not failed again when the queue is lost
    // while the compositor holds it.
    exported { queue, context, textures, log in
      guard
        case .submitted(let frame) = queue.present(
          .clear(1), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      queue.withBackend { $0.withBase { $0.events = [.rendered(serial: frame.serial)] } }
      _ = queue.poll(now: 2, textures: &textures)
      XCTAssertEqual(queue.epochEnded(textures: &textures), .queueLost)
      XCTAssertEqual(log.values, [frame.signalValue])
    }
  }

  func testAFenceThatRefusesIsNotSignaledAgain() {
    let log = FenceLog()
    log.accepts = 1
    exported(log: log) { queue, context, textures, log in
      var frames: [KMetalFrame] = []
      for round in 0..<3 {
        guard
          case .submitted(let frame) = queue.present(
            .clear(1), deadline: 99, now: UInt64(round), context: context, textures: &textures)
        else { return XCTFail() }
        frames.append(frame)
        queue.withBackend {
          $0.withBase {
            $0.events = [.rendered(serial: frame.serial), .released(serial: frame.serial)]
          }
        }
        XCTAssertEqual(
          queue.poll(now: 50, textures: &textures), .gpuCompleted(frame, late: false))
        XCTAssertEqual(queue.poll(now: 50, textures: &textures), .released(frame))
      }
      // The client's own view of the timeline is unharmed.
      XCTAssertEqual(queue.event.value, frames[2].signalValue)
      XCTAssertEqual(log.values, [frames[0].signalValue])
      XCTAssertTrue(queue.withBackend { $0.fenceLost })
      XCTAssertEqual(queue.withBackend { $0.fenceValue }, frames[0].signalValue)
    }
  }

  func testExportingForwardsTheExactSourceAndProtectionFacts() {
    var backend = ScriptedBackend()
    backend.sourceRequirement = KMetalTextureRequirement(format: 7, layout: 9, compression: 0)
    backend.outputProtection = .protected(level: 3)
    exported(backend) { queue, _, _, _ in
      XCTAssertEqual(queue.withBackend { $0.sourceRequirement }, backend.sourceRequirement)
      XCTAssertEqual(queue.withBackend { $0.outputProtection }, .protected(level: 3))
    }
  }

  func testAnExportedFrameCostsTheSameHoweverLongTheTimeline() {
    let log = FenceLog()
    log.keep = false
    exported(from: 7, log: log) { queue, context, textures, log in
      var now: UInt64 = 1
      flat("kmetal driver exported present+complete+release", iterations: 200_000, batch: 20_000) { _ in
        now += 4
        guard
          case .submitted(let frame) = queue.present(
            .clear(3), deadline: now + 3, now: now, context: context, textures: &textures)
        else { return false }
        queue.withBackend {
          $0.withBase {
            $0.submitted.removeAll(keepingCapacity: true)
            $0.events.append(.rendered(serial: frame.serial))
            $0.events.append(.released(serial: frame.serial))
          }
        }
        return queue.poll(now: now + 1, textures: &textures) == .gpuCompleted(frame, late: false)
          && queue.poll(now: now + 2, textures: &textures) == .released(frame)
          && log.last == frame.signalValue
      }
      XCTAssertEqual(log.count, 200_000)
    }
  }
}
