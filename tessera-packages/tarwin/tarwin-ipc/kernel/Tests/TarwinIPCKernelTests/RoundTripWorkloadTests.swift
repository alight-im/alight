import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinIPCRoundTrip
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSched
import TarwinSyscall
import XCTest

/// The round-trip workload's kernel, as one thread of the rig: the three
/// system calls of the kernel's service context, given the argument words a
/// user process gives them. The workload's buffers are in the thread's
/// window of the user memory.
private struct WorkloadThread: RoundTripKernel {
  let rig: ServiceRig
  let host: Host
  let channel: UInt64
  /// Requests received while the CPU charged another thread's scheduling
  /// context: the calls served on their caller's donation.
  var donated: UInt64 = 0
  var transaction: UInt64 = 0
  var calls: BlockingChannelCalls<Services>
  var receives: ServiceReceiveCalls<Services>
  var replies: ServiceReplyCalls<Services>

  init(
    _ rig: ServiceRig, _ process: UnsafeMutablePointer<ProcessCallState>, slot: Int,
    channel: UInt64
  ) {
    self.rig = rig
    host = rig.host
    self.channel = channel
    let context = Services(
      calls: rig.host.context(process, thread: slot, objectWait: true),
      services: UnsafePointer(rig.services), areas: rig.areas, memory: Memory(host: rig.host),
      transfers: ValueAccountingTransfers(host: rig.host))
    calls = BlockingChannelCalls(context: context)
    receives = ServiceReceiveCalls(context: context)
    replies = ServiceReplyCalls(context: context)
  }

  /// The slot's window of user memory: request at its start, response in
  /// its second half.
  static func window(_ host: Host, slot: Int) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(host.words) + slot * 4096, count: 4096)
  }

  private func address(_ pointer: UnsafeRawPointer?) -> UInt64 {
    Host.userBase + UInt64(pointer! - UnsafeRawPointer(host.words))
  }

  mutating func call(
    request: UnsafeMutableRawBufferPointer, response: UnsafeMutableRawBufferPointer
  ) -> Int? {
    transaction += 1
    request.storeBytes(of: transaction.littleEndian, as: UInt64.self)
    let result = calls.call(
      TarwinCall.channelCall,
      [
        channel, address(request.baseAddress), UInt64(request.count), 0, 0,
        address(response.baseAddress), UInt64(response.count), 0, 0, .max, 0, 0,
      ])
    return result.status == 0 ? Int(result.first) : nil
  }

  mutating func receive(request: UnsafeMutableRawBufferPointer)
    -> (transaction: UInt64, bytes: Int)?
  {
    let result = receives.call(
      TarwinCall.serviceReceive,
      [channel, address(request.baseAddress), UInt64(request.count), 0, 0, .max])
    if result.status == 0, rig.cpus[0].charging != rig.cpus[0].running { donated += 1 }
    return result.status == 0 ? (result.first, Int(result.second >> 32)) : nil
  }

  mutating func replyAndReceive(
    transaction: UInt64, message: UnsafeMutableRawBufferPointer, responseBytes: Int
  ) -> RoundTripNext {
    let result = replies.call(
      TarwinCall.serviceReply,
      [
        channel, transaction, address(message.baseAddress),
        ServiceReplyWait.byteWord(count: UInt64(responseBytes), capacity: UInt64(message.count)),
        0, ServiceReplyWait.handleWord(count: 0, capacity: 0),
      ])
    guard result.status == 0 else { return .failed }
    guard result.first != 0 else { return .replied }
    if rig.cpus[0].charging != rig.cpus[0].running { donated += 1 }
    return .request(transaction: result.first, bytes: Int(result.second >> 32))
  }

  mutating func now() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }
}

/// The section 34.2 round-trip workload against the kernel's synchronous
/// calls (Tarwin §16.4): two processes on one CPU, the server in
/// `RoundTripServer.serve`, the client in `RoundTripClient.run`. The CPU is
/// two host threads handing a baton, so the value is the host's and proves
/// nothing about the gate; what is checked is that the workload measures
/// the path the gate is about.
final class RoundTripWorkloadTests: XCTestCase {
  func testEveryCallOfATrialSwitchesDirectlyOnTheCallersContextAndTheServerEndsWithTheChannel() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let warmup: UInt64 = 50
    let rounds: UInt64 = 400

    // The server outranks the client, so it is back in Service.receive
    // before the client's next call: every call finds it waiting.
    let serving = rig.thread(0, on: 0, qos: SchedClass.interactive) { () -> (UInt64, UInt64) in
      var thread = WorkloadThread(rig, world.server, slot: 0, channel: channel.b)
      let served = RoundTripServer.serve(
        &thread, scratch: WorkloadThread.window(rig.host, slot: 0))
      return (served, thread.donated)
    }
    let calling = rig.thread(1, on: 0, qos: SchedClass.background) {
      () -> (RoundTripResult, Int, UInt64) in
      var thread = WorkloadThread(rig, world.client, slot: 1, channel: channel.a)
      let window = WorkloadThread.window(rig.host, slot: 1)
      let result = RoundTripClient.run(
        &thread, request: UnsafeMutableRawBufferPointer(rebasing: window[..<64]),
        response: UnsafeMutableRawBufferPointer(rebasing: window[2048..<2112]), warmup: warmup,
        rounds: rounds)
      let queued = rig.services.pointee.queuedCount
      // The trial is over: closing the client's end ends the server's wait.
      var handles = ServiceThread(rig, world.client, slot: 1)
      return (result, queued, handles.close(channel.a))
    }
    guard let called = calling.result(), let served = serving.result() else { return }
    XCTAssertEqual(called.0.rounds, rounds)
    XCTAssertEqual(called.0.failures, 0)
    XCTAssertNotNil(called.0.picosecondsEach)
    // No request waited in the channel's queue.
    XCTAssertEqual(called.1, 0)
    XCTAssertEqual(called.2, 0)
    XCTAssertEqual(served.0, warmup + rounds)
    // Each of them ran the server on the client's scheduling context.
    XCTAssertEqual(served.1, warmup + rounds)
  }
}
