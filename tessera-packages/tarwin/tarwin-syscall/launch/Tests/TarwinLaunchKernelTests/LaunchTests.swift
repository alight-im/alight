import Synchronization
import TarwinABI
import TarwinLaunchKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// `Process.launch` through the kernel: the parent's request and handles
/// reach the Launcher, and the Launcher's answer reaches the parent's port
/// (Tarwin §11.2; LibTessera §11.2, §11.3).
final class LaunchTests: XCTestCase {
  let transferable = TarwinRights.read | TarwinRights.write | TarwinRights.transfer

  /// A parent, a Launcher holding the `Launch` resource, and the parent's
  /// handle to an executable.
  struct World {
    let host: Host
    var parent: Caller
    var launcher: Caller
    let resource: UInt64
    let executable: (name: UInt64, koid: UInt64)

    init(_ host: Host = Host(), launcherHandles: Int = 600) {
      self.host = host
      parent = Caller(host, memory: 0)
      launcher = Caller(host, handles: launcherHandles, memory: 8192)
      resource = launcher.install(host.launchResource, rights: ResourceDirectory.maximumRights)
      executable = parent.object(
        TarwinKind.node, rights: TarwinRights.read | TarwinRights.execute)
    }

    /// What the Launcher makes for a child: a process and the parent's end
    /// of the private channel.
    mutating func child() -> (process: UInt64, channel: UInt64, koid: UInt64) {
      let process = launcher.object(
        TarwinKind.process,
        rights: TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage
          | TarwinRights.duplicate | TarwinRights.transfer)
      let channel = launcher.object(TarwinKind.channel)
      return (process.name, channel.name, process.koid)
    }
  }

  func testARequestReachesTheLauncherAndItsAnswerTheParent() {
    var world = World()
    let input = world.parent.object(TarwinKind.channel)
    let extra = world.parent.object(TarwinKind.memory)
    let arguments = world.parent.object(TarwinKind.memory, rights: TarwinRights.read)
    let before = world.parent.handleCount()

    let submitted = world.parent.launch(
      world.executable.name, name: "worker", arguments: arguments.name,
      entries: [
        (9, 0, input.name), (4096, UInt32(TarwinRights.read), extra.name),
      ], flags: 1, stackSize: 1 << 20)
    XCTAssertEqual(submitted.code, 0)
    // The startup handles left the parent (LibTessera §11.2); it keeps the
    // executable and the arguments.
    XCTAssertNil(world.parent.held(input.name))
    XCTAssertNil(world.parent.held(extra.name))
    XCTAssertNotNil(world.parent.held(world.executable.name))
    XCTAssertNotNil(world.parent.held(arguments.name))
    XCTAssertEqual(world.parent.handleCount(), before - 2)
    XCTAssertEqual(world.host.requestsAnnounced, 1)
    XCTAssertNil(world.host.take())

    let request = world.launcher.next(world.resource).request!
    XCTAssertEqual(request.parent, world.parent.process.pointee.koid)
    XCTAssertEqual(request.job, world.parent.process.pointee.job)
    XCTAssertEqual(request.name, "worker")
    XCTAssertEqual(request.flags, 1)
    XCTAssertEqual(request.stackSize, 1 << 20)
    XCTAssertEqual(request.entries.map(\.tag), [14, 8, 9, 4096])
    // The Launcher holds what the parent held, by the same objects.
    let node = world.launcher.held(request.handle(tag: 14)!, TarwinKind.node)!
    XCTAssertEqual(node.koid, world.executable.koid)
    XCTAssertEqual(node.rights, TarwinRights.read | TarwinRights.execute)
    XCTAssertEqual(world.launcher.held(request.handle(tag: 8)!)?.koid, arguments.koid)
    let moved = world.launcher.held(request.handle(tag: 9)!, TarwinKind.channel)!
    XCTAssertEqual(moved.koid, input.koid)
    XCTAssertEqual(moved.rights, transferable)
    // A narrowed entry carries no right outside its mask but the one the
    // Launcher needs to pass it on, and the mask beside it.
    let narrowed = world.launcher.held(request.handle(tag: 4096)!)!
    XCTAssertEqual(narrowed.koid, extra.koid)
    XCTAssertEqual(narrowed.rights, TarwinRights.read | TarwinRights.transfer)
    XCTAssertEqual(request.entries[3].rights, UInt32(TarwinRights.read))
    XCTAssertNil(world.launcher.next(world.resource).request)

    let child = world.child()
    let answered = world.launcher.complete(
      world.resource, request.id, process: child.process, channel: child.channel)
    XCTAssertEqual(answered.status, 0)
    XCTAssertEqual(answered.first, 1)
    XCTAssertNil(world.launcher.held(child.process))
    XCTAssertNil(world.launcher.held(child.channel))

    let completion = world.host.take()!
    XCTAssertEqual(completion.key, submitted.key)
    XCTAssertEqual(completion.kind, 5)
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(completion.aux, child.koid)
    let process = world.parent.held(completion.result0, TarwinKind.process)!
    XCTAssertEqual(process.koid, child.koid)
    XCTAssertEqual(
      process.rights,
      TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage | TarwinRights.duplicate)
    XCTAssertNotNil(world.parent.held(completion.result1, TarwinKind.channel))
    // The request is over: its id names nothing.
    XCTAssertEqual(world.launcher.complete(world.resource, request.id, status: 90).code, 20)
  }

  func testLaunchesAreAnsweredInWhateverOrderTheLauncherFinishesThem() {
    var world = World()
    let slow = world.parent.launch(world.executable.name, name: "slow")
    let fast = world.parent.launch(world.executable.name, name: "fast")
    let first = world.launcher.next(world.resource).request!
    let second = world.launcher.next(world.resource).request!
    XCTAssertEqual([first.name, second.name], ["slow", "fast"])

    var child = world.child()
    XCTAssertEqual(
      world.launcher.complete(
        world.resource, second.id, process: child.process, channel: child.channel
      ).first, 1)
    // The later launch does not wait for the earlier one.
    XCTAssertEqual(world.host.take()?.key, fast.key)
    child = world.child()
    XCTAssertEqual(
      world.launcher.complete(
        world.resource, first.id, process: child.process, channel: child.channel
      ).first, 1)
    XCTAssertEqual(world.host.take()?.key, slow.key)
  }

  func testTheJobTheParentNamesGoesToTheLauncher() {
    var world = World()
    let job = world.parent.install(
      world.host.tasks.pointee.rootJob, rights: TarwinRights.manage | TarwinRights.inspect)
    XCTAssertEqual(world.parent.launch(world.executable.name, job: job).code, 0)
    let request = world.launcher.next(world.resource).request!
    XCTAssertEqual(request.entries.map(\.tag), [14, 13])
    let held = world.launcher.held(request.handle(tag: 13)!, TarwinKind.job)!
    XCTAssertEqual(held.rights, TarwinRights.manage | TarwinRights.inspect)
    XCTAssertNotNil(world.parent.held(job))
  }

  func testACallerWithoutAuthorityIsRefusedAndKeepsItsHandles() {
    var world = World()
    let input = world.parent.object(TarwinKind.channel)
    let entries: [(tag: UInt32, rights: UInt32, handle: UInt64)] = [(9, 0, input.name)]

    world.host.unentitled.insert(world.parent.process.pointee.koid)
    XCTAssertEqual(world.parent.launch(world.executable.name, entries: entries).code, 5)
    world.host.unentitled = []

    // Read without Execute is not the right to run it.
    let readable = world.parent.object(TarwinKind.node, rights: TarwinRights.read)
    XCTAssertEqual(world.parent.launch(readable.name, entries: entries).code, 4)
    XCTAssertEqual(world.parent.launch(input.name, entries: entries).code, 3)
    XCTAssertEqual(world.parent.launch(0x7777, entries: entries).code, 2)
    XCTAssertEqual(
      world.parent.launch(world.executable.name, entries: entries, port: input.name).code, 3)

    XCTAssertNotNil(world.parent.held(input.name))
    XCTAssertNil(world.launcher.next(world.resource).request)
    XCTAssertEqual(world.host.requestsAnnounced, 0)
  }

  func testStartupHandlesMoveTogetherOrNotAtAll() {
    var world = World()
    let good = world.parent.object(TarwinKind.channel)
    let pinned = world.parent.object(TarwinKind.memory, rights: TarwinRights.read)
    let before = world.parent.handleCount()

    XCTAssertEqual(
      world.parent.launch(
        world.executable.name, entries: [(9, 0, good.name), (4096, 0, pinned.name)]
      ).code, 4)
    XCTAssertEqual(
      world.parent.launch(
        world.executable.name, entries: [(9, 0, good.name), (10, 0, good.name)]
      ).code, 2)
    XCTAssertEqual(
      world.parent.launch(
        world.executable.name, entries: [(9, 0, good.name), (10, 0, 0x5555)]
      ).code, 2)
    XCTAssertEqual(world.parent.handleCount(), before)
    XCTAssertNotNil(world.parent.held(good.name))
    XCTAssertNil(world.launcher.next(world.resource).request)
    XCTAssertNil(world.host.take())

    // The refusals left nothing behind: the same process can still launch.
    XCTAssertEqual(world.parent.launch(world.executable.name, entries: [(9, 0, good.name)]).code, 0)
    XCTAssertEqual(world.launcher.next(world.resource).request?.entries.count, 2)
  }

  func testAProcessHasABoundedShareOfThePool() {
    let host = Host(records: 3, perProcess: 2)
    var world = World(host)
    var other = Caller(host, memory: 16384)
    let theirs = other.object(TarwinKind.node, rights: TarwinRights.read | TarwinRights.execute)

    XCTAssertEqual(world.parent.launch(world.executable.name).code, 0)
    XCTAssertEqual(world.parent.launch(world.executable.name).code, 0)
    XCTAssertEqual(world.parent.launch(world.executable.name).code, 32)
    // Another process is not held back by the first one's share, only by
    // the pool.
    XCTAssertEqual(other.launch(theirs.name).code, 0)
    XCTAssertEqual(other.launch(theirs.name).code, 30)

    // An answer frees the share and the record.
    let request = world.launcher.next(world.resource).request!
    XCTAssertEqual(world.launcher.complete(world.resource, request.id, status: 32).status, 0)
    XCTAssertEqual(world.host.take()?.error, 32)
    XCTAssertEqual(world.parent.launch(world.executable.name).code, 0)
  }

  func testAPortWithNoRoomRefusesTheLaunchAndMovesNothing() {
    var world = World(Host(portSlots: 1))
    let input = world.parent.object(TarwinKind.channel)
    XCTAssertEqual(world.parent.launch(world.executable.name).code, 0)
    XCTAssertEqual(
      world.parent.launch(world.executable.name, entries: [(9, 0, input.name)]).code, 30)
    XCTAssertNotNil(world.parent.held(input.name))
    XCTAssertEqual(world.launcher.next(world.resource).request?.entries.count, 1)
    XCTAssertNil(world.launcher.next(world.resource).request)
  }

  func testTheLauncherTakesRequestsInOrderWhenItHasRoom() {
    // Room for the resource, the port and three more handles.
    var world = World(launcherHandles: 5)
    let first = world.parent.object(TarwinKind.channel)
    let second = world.parent.object(TarwinKind.channel)
    let third = world.parent.object(TarwinKind.channel)
    XCTAssertEqual(
      world.parent.launch(
        world.executable.name, name: "one",
        entries: [(9, 0, first.name), (10, 0, second.name), (11, 0, third.name)]
      ).code, 0)
    XCTAssertEqual(world.parent.launch(world.executable.name, name: "two").code, 0)

    // Four handles do not fit: nothing is taken, and the request stays the
    // first.
    let before = world.launcher.handleCount()
    XCTAssertEqual(world.launcher.next(world.resource).code, 33)
    XCTAssertEqual(world.launcher.handleCount(), before)

    var roomy = Caller(world.host, handles: 64, memory: 24576)
    let resource = roomy.install(
      world.host.launchResource, rights: ResourceDirectory.maximumRights)
    XCTAssertEqual(roomy.next(resource).request?.name, "one")
    XCTAssertEqual(world.launcher.next(world.resource).request?.name, "two")
  }

  func testOnlyTheLaunchResourceAuthorizesTheLauncherCalls() {
    var world = World()
    XCTAssertEqual(world.parent.launch(world.executable.name).code, 0)
    let other = world.launcher.install(
      world.host.otherResource, rights: ResourceDirectory.maximumRights)
    let channel = world.launcher.object(TarwinKind.channel)

    XCTAssertEqual(world.launcher.next(other).code, 4)
    XCTAssertEqual(world.launcher.next(channel.name).code, 3)
    XCTAssertEqual(world.launcher.next(0x4444).code, 2)
    XCTAssertEqual(world.launcher.complete(other, 0, status: 90).code, 4)
    // A buffer that could not hold the largest request is refused before
    // anything is taken.
    XCTAssertEqual(
      world.launcher.call(
        TarwinCall.launchNext, [world.resource, world.launcher.address(0), 1024]
      ).code, 1)
    XCTAssertNotNil(world.launcher.next(world.resource).request)
  }

  func testAnAnswerThatCannotMoveLeavesTheRequestOpen() {
    var world = World()
    XCTAssertEqual(world.parent.launch(world.executable.name).code, 0)
    let request = world.launcher.next(world.resource).request!
    let child = world.child()
    let fixed = world.launcher.object(TarwinKind.process, rights: TarwinRights.manage)

    XCTAssertEqual(
      world.launcher.complete(
        world.resource, request.id, process: fixed.name, channel: child.channel
      ).code, 4)
    XCTAssertEqual(
      world.launcher.complete(
        world.resource, request.id, process: child.channel, channel: child.channel
      ).code, 3)
    XCTAssertEqual(
      world.launcher.complete(
        world.resource, request.id, process: child.process, channel: child.process
      ).code, 3)
    XCTAssertEqual(
      world.launcher.complete(world.resource, request.id &+ 1 << 32, status: 90).code, 20)
    XCTAssertEqual(world.launcher.complete(world.resource, request.id, status: 1 << 40).code, 1)
    XCTAssertNotNil(world.launcher.held(child.process))
    XCTAssertNil(world.host.take())

    XCTAssertEqual(
      world.launcher.complete(
        world.resource, request.id, process: child.process, channel: child.channel
      ).first, 1)
    XCTAssertEqual(world.host.take()?.aux, child.koid)
  }

  func testAPortThatStoppedListeningHoldsNothing() {
    // The port closed while the Launcher worked.
    var world = World()
    XCTAssertEqual(world.parent.launch(world.executable.name).code, 0)
    let request = world.launcher.next(world.resource).request!
    let child = world.child()
    let before = world.parent.handleCount()
    world.host.port.close()
    let answered = world.launcher.complete(
      world.resource, request.id, process: child.process, channel: child.channel)
    XCTAssertEqual(answered.status, 0)
    XCTAssertEqual(answered.first, 0)
    XCTAssertEqual(world.parent.handleCount(), before)
    XCTAssertTrue(world.host.destroyed.contains(child.koid))
  }

  func testTerminatingParentCancelsQueuedAndTakenLaunchesExactlyOnce() {
    let host = Host(records: 4, perProcess: 4)
    var world = World(host)
    let input = world.parent.object(TarwinKind.channel)
    XCTAssertEqual(world.parent.launch(world.executable.name).code, 0)
    XCTAssertEqual(
      world.parent.launch(world.executable.name, entries: [(9, 0, input.name)]).code, 0)
    let taken = world.launcher.next(world.resource).request!

    world.host.end(world.parent.process)

    // Termination won the taken request's ownership race: the Launcher can
    // no longer answer it, and cancellation removed the queued one rather
    // than delivering it later. The startup handle the queued record still
    // held was closed exactly once, and the parent's launch quota was repaid.
    XCTAssertEqual(world.launcher.complete(world.resource, taken.id, status: 90).code, 20)
    XCTAssertNil(world.launcher.next(world.resource).request)
    XCTAssertTrue(host.destroyed.contains(input.koid))
    XCTAssertEqual(world.parent.process.pointee.pendingLaunches.load(ordering: .relaxed), 0)
  }

  func testCancellingOneParentPreservesTheQueueOfOtherParents() {
    let host = Host(records: 5, perProcess: 5)
    var world = World(host)
    var other = Caller(host, memory: 16_384)
    let otherExecutable = other.object(
      TarwinKind.node, rights: TarwinRights.read | TarwinRights.execute)

    XCTAssertEqual(other.launch(otherExecutable.name, name: "before").code, 0)
    XCTAssertEqual(world.parent.launch(world.executable.name, name: "cancelled").code, 0)
    XCTAssertEqual(other.launch(otherExecutable.name, name: "after").code, 0)

    host.end(world.parent.process)

    let first = world.launcher.next(world.resource).request
    let second = world.launcher.next(world.resource).request
    XCTAssertEqual(first?.name, "before")
    XCTAssertEqual(first?.parent, other.process.pointee.koid)
    XCTAssertEqual(second?.name, "after")
    XCTAssertEqual(second?.parent, other.process.pointee.koid)
    XCTAssertNil(world.launcher.next(world.resource).request)
    XCTAssertEqual(world.parent.process.pointee.pendingLaunches.load(ordering: .relaxed), 0)
    XCTAssertEqual(other.process.pointee.pendingLaunches.load(ordering: .relaxed), 2)
  }

  func testARequeuedLaunchIsChainedOnceAndCancelled() {
    let host = Host(records: 2, perProcess: 2)
    var world = World(host, launcherHandles: 2)
    XCTAssertEqual(world.parent.launch(world.executable.name).code, 0)

    // The Launcher has no free handle cell for the request's executable
    // grant, so `next` puts the record back at the head of the queue.
    XCTAssertEqual(world.launcher.next(world.resource).code, 33)
    host.end(world.parent.process)

    XCTAssertNil(world.launcher.next(world.resource).request)
    XCTAssertEqual(world.parent.process.pointee.pendingLaunches.load(ordering: .relaxed), 0)
  }

  func testTerminationDuringDeliveryWinsTheTakenPublicationRace() {
    var world = World()
    let submitted = world.parent.launch(world.executable.name)
    XCTAssertEqual(submitted.code, 0)

    // Terminate after `next` has dequeued the record but before it can
    // publish it as taken. The termination walk correctly finds nothing it
    // can own in the delivering state; publication must therefore concede
    // the race instead of leaving a taken launch behind the dead parent.
    world.host.terminateOnWrite = world.parent.process
    let request = world.launcher.next(world.resource).request
    XCTAssertNotNil(request)

    let completion = world.host.take()
    XCTAssertEqual(completion?.key, submitted.key)
    XCTAssertEqual(completion?.error, 26)
    XCTAssertEqual(world.parent.process.pointee.pendingLaunches.load(ordering: .relaxed), 0)
    if let request {
      XCTAssertEqual(world.launcher.complete(world.resource, request.id, status: 90).code, 20)
    }
  }

  func testARequeueAfterTerminationIsCancelledNotPublished() {
    let host = Host(records: 2, perProcess: 2)
    var world = World(host, launcherHandles: 2)
    let submitted = world.parent.launch(world.executable.name)
    XCTAssertEqual(submitted.code, 0)

    // Model the interleaving in which termination passes while `next` owns
    // the record in delivering. A failed delivery caused by the Launcher's
    // full table must cancel the launch rather than requeue it where no
    // later termination edge will find it.
    world.parent.process.pointee.launchTermination.store(1, ordering: .releasing)
    XCTAssertEqual(world.launcher.next(world.resource).code, 33)

    XCTAssertNil(world.launcher.next(world.resource).request)
    let completion = world.host.take()
    XCTAssertEqual(completion?.key, submitted.key)
    XCTAssertEqual(completion?.error, 26)
    XCTAssertEqual(world.parent.process.pointee.pendingLaunches.load(ordering: .relaxed), 0)
  }

  func testAParentWithNoRoomLearnsItAndTheHandlesAreDropped() {
    let host = Host()
    var parent = Caller(host, handles: 3, memory: 0)
    var launcher = Caller(host, memory: 8192)
    let resource = launcher.install(host.launchResource, rights: ResourceDirectory.maximumRights)
    let executable = parent.object(TarwinKind.node, rights: TarwinRights.read | TarwinRights.execute)
    _ = parent.object(TarwinKind.memory)
    XCTAssertEqual(parent.launch(executable.name).code, 0)
    let request = launcher.next(resource).request!
    let process = launcher.object(TarwinKind.process)
    let channel = launcher.object(TarwinKind.channel)
    XCTAssertEqual(
      launcher.complete(resource, request.id, process: process.name, channel: channel.name).status,
      0)
    XCTAssertEqual(host.take()?.error, 33)
    XCTAssertEqual(parent.handleCount(), 3)
    XCTAssertNil(launcher.held(process.name))
    XCTAssertNil(launcher.held(channel.name))
    XCTAssertTrue(host.destroyed.contains(process.koid))
    XCTAssertTrue(host.destroyed.contains(channel.koid))
  }

  func testARestartedLauncherFailsWhatTheOldOneTook() {
    let host = Host(records: 4, perProcess: 4)
    var world = World(host)
    let keys = (0..<3).map { _ in world.parent.launch(world.executable.name).key }
    _ = world.launcher.next(world.resource).request!
    _ = world.launcher.next(world.resource).request!

    let failed = world.launcher.complete(world.resource, 0, status: 90)
    XCTAssertEqual(failed.status, 0)
    XCTAssertEqual(failed.first, 2)
    var answers: [Completion] = []
    while let completion = host.take() { answers.append(completion) }
    XCTAssertEqual(Set(answers.map(\.key)), Set(keys.prefix(2)))
    XCTAssertTrue(answers.allSatisfy { $0.error == 90 })
    // The one it had not taken still waits.
    XCTAssertNotNil(world.launcher.next(world.resource).request)
    XCTAssertEqual(world.launcher.complete(world.resource, 0, status: 0).code, 1)
  }

  func testARequestTheLauncherCannotReadFailsWithoutLeavingHandles() {
    var world = World()
    let input = world.parent.object(TarwinKind.channel)
    XCTAssertEqual(
      world.parent.launch(world.executable.name, entries: [(9, 0, input.name)]).code, 0)
    let before = world.launcher.handleCount()
    // Inside the user range, with nothing mapped there.
    let result = world.launcher.call(
      TarwinCall.launchNext,
      [world.resource, 0x4000_0000, UInt64(KernelLaunchSpace.maximumRequestBytes)])
    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(world.launcher.handleCount(), before)
    XCTAssertEqual(world.host.take()?.error, 90)
    XCTAssertTrue(world.host.destroyed.contains(input.koid))
    XCTAssertNil(world.launcher.next(world.resource).request)
  }
}
