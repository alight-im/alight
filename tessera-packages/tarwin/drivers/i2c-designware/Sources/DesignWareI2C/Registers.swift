// The register block of the Synopsys DesignWare APB I2C controller
// (DW_apb_i2c), as far as a bus master uses it. Every register is 32 bits
// wide and little-endian.

enum Register {
  static let control: UInt64 = 0x00
  static let target: UInt64 = 0x04
  static let dataCommand: UInt64 = 0x10
  static let standardHigh: UInt64 = 0x14
  static let standardLow: UInt64 = 0x18
  static let fastHigh: UInt64 = 0x1c
  static let fastLow: UInt64 = 0x20
  static let highSpeedHigh: UInt64 = 0x24
  static let highSpeedLow: UInt64 = 0x28
  static let interruptMask: UInt64 = 0x30
  static let rawInterrupts: UInt64 = 0x34
  static let receiveThreshold: UInt64 = 0x38
  static let transmitThreshold: UInt64 = 0x3c
  static let clearInterrupts: UInt64 = 0x40
  static let clearAbort: UInt64 = 0x54
  static let enable: UInt64 = 0x6c
  static let status: UInt64 = 0x70
  static let transmitLevel: UInt64 = 0x74
  static let receiveLevel: UInt64 = 0x78
  static let dataHold: UInt64 = 0x7c
  static let abortSource: UInt64 = 0x80
  static let enableStatus: UInt64 = 0x9c
  static let fastSpikeLength: UInt64 = 0xa0
  static let highSpeedSpikeLength: UInt64 = 0xa4
  static let clockStuckTimeout: UInt64 = 0xac
  static let dataStuckTimeout: UInt64 = 0xb0
  static let parameters: UInt64 = 0xf4
  static let version: UInt64 = 0xf8
  static let type: UInt64 = 0xfc
  /// The end of the block.
  static let byteCount: UInt64 = 0x100
  /// Intel's wrapper around the block (its "private" registers): the
  /// function's reset lines.
  static let lpssResets: UInt64 = 0x204
  static let lpssByteCount: UInt64 = 0x208
}

enum Control {
  static let master: UInt32 = 1 << 0
  static let standardSpeed: UInt32 = 1 << 1
  static let fastSpeed: UInt32 = 2 << 1
  static let highSpeed: UInt32 = 3 << 1
  static let tenBitMaster: UInt32 = 1 << 4
  static let restartEnable: UInt32 = 1 << 5
  static let slaveDisable: UInt32 = 1 << 6
  static let busClear: UInt32 = 1 << 11
}

enum Target {
  static let tenBit: UInt32 = 1 << 12
}

enum Command {
  static let read: UInt32 = 1 << 8
  static let stop: UInt32 = 1 << 9
  static let restart: UInt32 = 1 << 10
}

enum Interrupt {
  static let receiveFull: UInt32 = 1 << 2
  static let transmitEmpty: UInt32 = 1 << 4
  static let transmitAbort: UInt32 = 1 << 6
  static let stopDetected: UInt32 = 1 << 9
}

enum Enable {
  static let enable: UInt32 = 1 << 0
  static let abort: UInt32 = 1 << 1
  static let dataStuckRecovery: UInt32 = 1 << 3
}

enum Status {
  static let masterActivity: UInt32 = 1 << 5
  static let dataStuckNotRecovered: UInt32 = 1 << 11
}

enum Abort {
  static let addressNotAcknowledged: UInt32 = 0b111
  static let dataNotAcknowledged: UInt32 = 1 << 3
  static let arbitrationLost: UInt32 = 1 << 12
  static let user: UInt32 = 1 << 16
  static let dataStuckLow: UInt32 = 1 << 17
  /// The cause bits; above them is a count of flushed commands.
  static let causes: UInt32 = (1 << 23) - 1
}

enum Component {
  /// "DW" and the part number, what the type register reads on every
  /// instance of the controller.
  static let type: UInt32 = 0x4457_0140
  /// The first version with the data hold register, "1.11a".
  static let dataHoldVersion: UInt32 = 0x3131_312a
}
