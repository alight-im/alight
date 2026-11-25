import FuzzCore

extension TvmmTpmFuzz {
  /// Scripts as the harness reads them.
  enum Script {
    static let window: UInt8 = 1, noEntropy: UInt8 = 2, shortEntropy: UInt8 = 4,
      longEntropy: UInt8 = 6, platformPassword: UInt8 = 8, slotPassword: UInt8 = 16,
      platformWritten: UInt8 = 32
    /// Indexes by their place in `TpmSession.handles`.
    static let slot: UInt8 = 0, counter: UInt8 = 1, platformIndex: UInt8 = 2, large: UInt8 = 3,
      readLocked: UInt8 = 4, writeLocked: UInt8 = 5, absent: UInt8 = 6, owner: UInt8 = 7

    static func raw(_ bytes: [UInt8], sized: Bool = true) -> [UInt8] {
      [sized ? 0x10 : 0, UInt8(bytes.count)] + bytes
    }
    static func startup(_ type: UInt8 = 0, defect: UInt8 = 0) -> [UInt8] { [1 | defect << 4, type] }
    static func shutdown(_ type: UInt8 = 0, defect: UInt8 = 0) -> [UInt8] { [2 | defect << 4, type] }
    static func selfTest(_ full: UInt8 = 1, defect: UInt8 = 0) -> [UInt8] { [3 | defect << 4, full] }
    /// Form: 0 one SHA-256 digest, 1 none, 2 two, 3 one SHA-1 digest.
    static func extend(_ pcr: UInt8, form: UInt8 = 0, fill: UInt8 = 0, defect: UInt8 = 0) -> [UInt8] {
      [4 | defect << 4, pcr, form | fill << 2]
    }
    /// Form: 0 one SHA-256 bank, 1 no bank, 2 SHA-384, 3 four bytes of selection.
    static func pcrRead(_ select: [UInt8], form: UInt8 = 0, defect: UInt8 = 0) -> [UInt8] {
      [5 | defect << 4, form] + select
    }
    static func random(_ count: UInt16, defect: UInt8 = 0) -> [UInt8] {
      [6 | defect << 4, UInt8(count & 0xff), UInt8(count >> 8)]
    }
    /// Places in `TpmSession.capabilities`, `properties` and `counts`.
    static func capability(
      _ capability: UInt8, from: UInt8 = 0, add: UInt8 = 0, count: UInt8 = 4, defect: UInt8 = 0
    ) -> [UInt8] {
      [7 | defect << 4, capability | count << 3, from | add << 3]
    }
    static func nvPublic(_ index: UInt8, defect: UInt8 = 0) -> [UInt8] { [8 | defect << 4, index] }
    /// Sizes and offsets by their place in `TpmSession.sizes` and `offsets`.
    static func nvRead(
      _ index: UInt8, as mode: UInt8 = 0, size: UInt8, offset: UInt8 = 0, defect: UInt8 = 0
    ) -> [UInt8] {
      [9 | defect << 4, index | mode << 3, size | offset << 3]
    }
    static func nvWrite(
      _ index: UInt8, as mode: UInt8 = 0, size: UInt8, offset: UInt8 = 0, fill: UInt8 = 0x5a,
      defect: UInt8 = 0
    ) -> [UInt8] {
      [10 | defect << 4, index | mode << 3, size | offset << 3, fill]
    }
    static func nvIncrement(_ index: UInt8, as mode: UInt8 = 0, defect: UInt8 = 0) -> [UInt8] {
      [11 | defect << 4, index | mode << 3]
    }
    static let requestLocality: [UInt8] = [12, 0], relinquish: [UInt8] = [12, 1],
      commandReady: [UInt8] = [12, 2], go: [UInt8] = [12, 3], status: [UInt8] = [12, 4],
      detach: [UInt8] = [12, 7]
    static func readData(_ count: UInt8) -> [UInt8] { [12, 5 | (count - 1) << 3] }
    static func register(_ place: UInt8, _ value: UInt8) -> [UInt8] { [12, 6 | place << 3, value] }
    static func data(_ bytes: [UInt8]) -> [UInt8] { [13 | UInt8(bytes.count) << 4] + bytes }
    static func look(_ place: UInt8) -> [UInt8] { [14, place] }
    static func delivery(_ how: UInt8) -> [UInt8] { [15 | how << 4] }
  }

  public static func seeds() -> [[UInt8]] {
    typealias S = Script
    func script(_ shape: UInt8, _ steps: [[UInt8]]) -> [UInt8] { [shape] + steps.flatMap { $0 } }
    /// What the boot chain does (decisions BO-003, BO-004, BO-012 and
    /// BO-054): start, measure, read back, draw the platform secret, read
    /// and write the slot object, advance the counter.
    let boot: [[UInt8]] = [
      S.startup(), S.selfTest(), S.extend(8, fill: 3), S.extend(9, fill: 9),
      S.pcrRead([0, 0x07, 0]), S.random(32), S.nvPublic(S.slot), S.nvRead(S.slot, size: 3),
      S.nvWrite(S.slot, size: 3), S.nvPublic(S.counter), S.nvIncrement(S.counter),
      S.nvRead(S.counter, size: 2), S.capability(3, from: 2), S.capability(1),
    ]
    var seeds: [[UInt8]] = [
      script(0, boot),
      // Through the window: once with the locality kept and the FIFO
      // re-armed after every response, and once with the locality given up.
      script(S.window, [S.delivery(6)] + boot),
      script(S.window | S.platformPassword | S.slotPassword, [S.delivery(7)] + boot + [S.shutdown(1)]),
      // Capabilities read in pages, from the middle, past the end and of
      // kinds outside the profile.
      script(0, [
        S.startup(), S.capability(0, count: 1), S.capability(0, from: 1, add: 1),
        S.capability(1, count: 1), S.capability(1, from: 5, count: 2), S.capability(1, from: 7),
        S.capability(2), S.capability(2, count: 0), S.capability(3, from: 2, count: 0),
        S.capability(3, from: 2, add: 30, count: 3), S.capability(3, from: 4),
        S.capability(4), S.capability(7), S.capability(3, from: 2, count: 6),
        S.capability(3, from: 2, count: 7), S.capability(0, defect: 1), S.capability(0, defect: 4),
      ]),
      // Commands before the TPM is started, a start with a state nobody
      // saved, and malformed starts.
      script(0, [
        S.pcrRead([1, 0, 0]), S.random(4), S.raw([0x80, 0x01, 0, 0, 0, 0, 0, 0, 0x01, 0x7a]),
        S.startup(1), S.startup(2), S.startup(0, defect: 1), S.startup(0, defect: 4),
        S.startup(), S.selfTest(2), S.selfTest(0, defect: 2), S.shutdown(3),
      ]),
      // Headers that are not one: short, a size that is not the length,
      // tags that do not exist, commands outside the profile.
      script(0, [
        S.startup(), S.raw([0x80, 0x01, 0, 0], sized: false),
        S.raw([0x80, 0x01, 0, 0, 0, 0x0b, 0, 0, 0x01, 0x7b, 0, 4], sized: false),
        S.raw([0x80, 0x01, 0, 0, 0, 0, 0, 0, 0x01, 0x5e]),
        S.raw([0x80, 0x01, 0, 0, 0, 0, 0, 0, 0x01, 0x91, 0, 0, 0, 0]),
        S.raw([0x80, 0x02, 0, 0, 0, 0, 0x20, 0, 0x01, 0x44, 0, 0]), S.random(8, defect: 5),
        S.random(8, defect: 3), S.random(8, defect: 4), S.random(0), S.random(8, defect: 1),
      ]),
      // PCRs: every extendable one, the locality PCRs, PCRs that do not
      // exist, digest lists of other shapes, sessions that are not the
      // empty password, and selections of other shapes.
      script(0, [
        S.startup(), S.extend(0), S.extend(16, fill: 1), S.extend(23, fill: 2), S.extend(17),
        S.extend(22), S.extend(24), S.extend(31), S.extend(1, form: 1), S.extend(1, form: 2),
        S.extend(1, form: 3), S.extend(1, defect: 6), S.extend(1, defect: 7),
        S.extend(1, defect: 8), S.extend(1, defect: 9), S.extend(1, defect: 10),
        S.extend(1, defect: 11), S.extend(1, defect: 12), S.extend(1, defect: 14),
        S.extend(1, defect: 4), S.extend(1, defect: 1), S.extend(1, defect: 2),
        S.pcrRead([0x03, 0x01, 0x80]), S.pcrRead([0, 0, 0]), S.pcrRead([0, 0, 0], form: 1),
        S.pcrRead([1, 0, 0], form: 2), S.pcrRead([1, 0, 0], form: 3),
        S.pcrRead([1, 0, 0], defect: 1), S.pcrRead([1, 0, 0], defect: 4),
      ]),
      // Indexes: read and written by whoever may and whoever may not,
      // locked, never written, absent, in part, past the end, counters
      // written and ordinary indexes counted.
      script(S.platformPassword | S.slotPassword, [
        S.startup(), S.nvPublic(S.large), S.nvPublic(S.absent), S.nvPublic(S.owner),
        S.nvPublic(S.slot, defect: 1), S.nvRead(S.slot, size: 3), S.nvRead(S.slot, as: 2, size: 3),
        S.nvRead(S.slot, as: 1, size: 3), S.nvRead(S.slot, as: 3, size: 3),
        S.nvRead(S.slot, size: 3, defect: 6), S.nvRead(S.slot, size: 3, defect: 11),
        S.nvRead(S.slot, size: 3, defect: 13), S.nvRead(S.slot, size: 3, defect: 15),
        S.nvRead(S.slot, size: 2, offset: 2), S.nvRead(S.slot, size: 2, offset: 3),
        S.nvRead(S.slot, size: 0), S.nvRead(S.slot, size: 1, offset: 7),
        S.nvRead(S.large, size: 5), S.nvRead(S.large, size: 5, offset: 5),
        S.nvRead(S.large, size: 5, offset: 6), S.nvRead(S.readLocked, size: 2),
        S.nvRead(S.absent, size: 1), S.nvRead(S.slot, size: 3, defect: 2),
        S.nvWrite(S.slot, size: 3), S.nvWrite(S.slot, size: 2), S.nvWrite(S.slot, as: 1, size: 3),
        S.nvWrite(S.slot, size: 3, defect: 6), S.nvWrite(S.large, size: 5, offset: 5),
        S.nvWrite(S.large, size: 5, offset: 6), S.nvWrite(S.large, size: 0),
        S.nvWrite(S.large, size: 1, offset: 6, fill: 9), S.nvWrite(S.writeLocked, size: 2),
        S.nvWrite(S.counter, size: 2), S.nvWrite(S.absent, size: 1),
        S.nvWrite(S.large, size: 2, defect: 1), S.nvIncrement(S.counter),
        S.nvIncrement(S.counter, as: 2), S.nvIncrement(S.counter, defect: 6),
        S.nvIncrement(S.slot), S.nvIncrement(S.absent), S.nvIncrement(S.counter, defect: 2),
        S.nvIncrement(S.counter, defect: 9),
      ]),
      // The platform's index, written before it can be read.
      script(S.platformPassword, [
        S.startup(), S.nvWrite(S.platformIndex, size: 3, offset: 2), S.nvRead(S.platformIndex, size: 4),
        S.nvRead(S.platformIndex, as: 2, size: 4), S.nvPublic(S.platformIndex),
      ]),
      script(S.platformWritten, [S.startup(), S.nvRead(S.platformIndex, size: 4)]),
      // An entropy service that has nothing, too little or too much.
      script(S.noEntropy, [S.startup(), S.random(8), S.random(0)]),
      script(S.shortEntropy, [S.startup(), S.random(8)]),
      script(S.longEntropy | S.window, [S.delivery(7), S.startup(), S.random(8)]),
      // A stop that saves the PCRs and one that does not.
      script(0, [S.startup(), S.extend(2), S.shutdown(1), S.pcrRead([4, 0, 0]), S.extend(2)]),
      script(0, [S.startup(), S.shutdown(0), S.random(4), S.shutdown(0, defect: 2)]),
      // The window used as no driver would: bytes before the locality and
      // before commandReady, GO on half a command, a response read in
      // part and abandoned, read past its end, the locality given up
      // mid-command, registers that are not there, a header whose size is
      // no size, the transport detached.
      script(S.window, [
        S.data([0x80, 0x01]), S.go, S.requestLocality, S.data([0x80, 0x01]), S.go, S.status,
        S.commandReady, S.commandReady, S.go, S.startup(), S.relinquish, S.delivery(2), S.random(8),
        S.readData(2), S.delivery(0), S.random(4), S.readData(3), S.relinquish, S.delivery(1),
        S.pcrRead([1, 0, 0]), S.relinquish, S.go, S.requestLocality, S.delivery(3), S.random(4),
        S.commandReady, S.readData(1), S.delivery(0), S.register(0, 0x22), S.register(4, 0x60),
        S.register(9, 1), S.register(12, 0xff), S.look(8), S.look(10), S.look(11), S.look(15),
        S.look(0), S.commandReady, S.data([0x80, 0x01, 0, 0, 0, 2, 0, 0, 0x01, 0x7b, 0, 4]),
        S.go, S.status, S.relinquish, S.delivery(4), S.random(2), S.delivery(5), S.relinquish,
        S.random(2), S.delivery(0), S.random(2), S.detach, S.random(2),
      ]),
    ]
    // Regression scripts for findings the TPM's owner fixed.
    seeds += [
      // The guest stops the TPM and starts it again without a reset.
      script(0, [S.startup(), S.extend(8, fill: 3), S.shutdown(0), S.startup(), S.extend(8, fill: 5)]),
      script(0, [S.startup(), S.extend(8, fill: 3), S.shutdown(1), S.startup(1)]),
      // More PCRs read than a digest list holds.
      script(0, [S.startup(), S.pcrRead([0xff, 0x01, 0])]),
      // More random bytes than a digest of this TPM.
      script(0, [S.startup(), S.random(33)]),
      // An index nobody has written, read.
      script(0, [S.startup(), S.nvRead(S.platformIndex, size: 4)]),
      // A read larger than the buffer the TPM states.
      script(0, [S.startup(), S.nvRead(S.large, size: 6)]),
      // A second command after the first's response was read to its end.
      script(S.window, [S.startup(), S.random(4)]),
      script(S.window, [S.delivery(6), S.startup(), S.random(4)]),
      // A command abandoned part way, then another.
      script(S.window, [
        S.startup(), S.requestLocality, S.commandReady, S.data([0x80, 0x01, 0, 0]), S.commandReady,
        S.random(4),
      ]),
    ]
    return seeds
  }
}
