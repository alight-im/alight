// A small machine description for the device inventory tests: a PCI
// Express root with a bridge and devices behind it, legacy and
// memory-mapped platform devices, status and initialization methods, power
// and wake objects. regenerate.py records what ACPICA's acpiexec returns
// for the T### methods.
DefinitionBlock ("", "DSDT", 2, "TESSRA", "MACHINE", 1)
{
  Name (INIC, 0)          // how many _INI methods have run
  Name (ORDR, "")         // the order they ran in

  Scope (\_SB)
  {
    Method (_INI) { INIC++ ORDR = Concatenate (ORDR, "S") }

    OperationRegion (PLAT, SystemMemory, 0xFED40000, 0x10)
    Field (PLAT, ByteAcc, NoLock, Preserve) { UPRS, 1, , 7, PWRS, 8 }

    Device (PCI0)
    {
      Name (_HID, EisaId ("PNP0A08"))
      Name (_CID, EisaId ("PNP0A03"))
      Name (_UID, 0)
      Name (_SEG, 1)
      Name (_BBN, 0x20)
      Name (_CCA, 1)
      Method (_INI) { INIC++ ORDR = Concatenate (ORDR, "P") }
      Name (_CRS, ResourceTemplate ()
      {
        WordBusNumber (ResourceProducer, MinFixed, MaxFixed, PosDecode, 0, 0x20, 0x3F, 0, 0x20)
        IO (Decode16, 0x0CF8, 0x0CF8, 1, 8)
        WordIO (ResourceProducer, MinFixed, MaxFixed, PosDecode, EntireRange, 0, 0x1000, 0xFFFF, 0, 0xF000)
        DWordMemory (ResourceProducer, PosDecode, MinFixed, MaxFixed, NonCacheable, ReadWrite, 0, 0xC0000000, 0xFEBFFFFF, 0, 0x3EC00000)
        QWordMemory (ResourceProducer, PosDecode, MinFixed, MaxFixed, NonCacheable, ReadWrite, 0, 0x800000000, 0xFFFFFFFFF, 0, 0x800000000)
      })
      Name (_PRT, Package ()
      {
        Package () {0x0001FFFF, 0, 0, 0x10},
        Package () {0x0001FFFF, 1, 0, 0x11},
      })

      // The host bridge function itself.
      OperationRegion (HBCF, PCI_Config, 0x40, 0x10)
      Field (HBCF, ByteAcc, NoLock, Preserve) { HB40, 8 }

      Device (NIC0)
      {
        Name (_ADR, 0x00030001)
        Name (_PRW, Package () {0x09, 4})
        Method (_PS0) {}
        Method (_PS3) {}
        OperationRegion (CFG0, PCI_Config, 0, 0x40)
        Field (CFG0, WordAcc, NoLock, Preserve) { VEND, 16, DEVI, 16, Offset (0x10), BAR0, 32 }
      }

      Device (BRG0)
      {
        Name (_ADR, 0x001C0000)
        Device (SSD0)
        {
          Name (_ADR, 0x00000000)
          OperationRegion (CFG1, PCI_Config, 0, 0x40)
          Field (CFG1, DWordAcc, NoLock, Preserve) { IDS1, 32 }
        }
      }
    }

    Device (UAR0)
    {
      Name (_HID, EisaId ("PNP0501"))
      Name (_UID, 3)
      Method (_STA) { If (UPRS) { Return (0x0F) } Return (0) }
      Method (_INI) { INIC++ ORDR = Concatenate (ORDR, "U") }
      Name (_CRS, ResourceTemplate ()
      {
        IO (Decode16, 0x03F8, 0x03F8, 1, 8)
        IRQ (Edge, ActiveHigh, Exclusive) {4}
      })
    }

    Device (HPET)
    {
      Name (_HID, EisaId ("PNP0103"))
      Method (_CRS, 0, Serialized)
      {
        Name (TMPL, ResourceTemplate ()
        {
          Memory32Fixed (ReadOnly, 0, 0x400, BASE)
          Interrupt (ResourceConsumer, Level, ActiveLow, Shared, , , ) {0x28, 0x29}
        })
        CreateDWordField (TMPL, BASE._BAS, ADDR)
        ADDR = 0xFED00000
        Return (TMPL)
      }
    }

    Device (VIO0)
    {
      Name (_HID, "LNRO0005")
      Name (_UID, "virtio-console")
      Name (_CCA, 0)
      Name (_DSD, Package ()
      {
        ToUUID ("daffd814-6eba-4d8c-8a91-bc9bbf4aa301"),
        Package ()
        {
          "clock-frequency", 0x000F4240,
          "pin-count", 4,
          "blob", Buffer () {0xAA, 0x55},
          "nested", Package () {1, "x", Buffer () {0}},
          "self-reference", VIO0
        },
        ToUUID ("dbb8e3e6-5887-4c35-b59b-7ec245d85820"),
        Package () {"ignored", 1}
      })
      Name (_CRS, ResourceTemplate ()
      {
        QWordMemory (ResourceConsumer, PosDecode, MinFixed, MaxFixed, NonCacheable, ReadWrite, 0, 0x10000000000, 0x10000000FFF, 0, 0x1000)
        Interrupt (ResourceConsumer, Edge, ActiveHigh, Exclusive, , , ) {0x30}
        GpioInt (Edge, ActiveLow, Exclusive, PullUp, 0, "\\_SB.GPI0") {7}
      })
      Name (_PR0, Package () {PWRR})
      Name (_PR2, Package () {PWRR})
      Method (PWON, 1) { PWRS = Arg0 Return (PWRS) }
      Method (PAIR, 2) { Local0 = Package (2) {} Local0 [0] = Arg0 + Arg1 Local0 [1] = Arg0 * Arg1 Return (Local0) }
      Method (VOID) { PWRS = 0x55 }
      Method (TEXT) { Return ("not scalar") }
    }

    PowerResource (PWRR, 0, 0)
    {
      Method (_STA) { Return (1) }
      Method (_ON) {}
      Method (_OFF) {}
    }

    // Not present and not functioning: nothing below it is enumerated or
    // initialized.
    Device (GONE)
    {
      Name (_HID, "TEST0001")
      Name (_STA, 0)
      Method (_INI) { INIC++ ORDR = Concatenate (ORDR, "G") }
      Device (KID0)
      {
        Name (_HID, "TEST0002")
        Method (_INI) { INIC++ ORDR = Concatenate (ORDR, "K") }
      }
    }

    // Not present but functioning: a bus whose children are still there.
    Device (BUS0)
    {
      Name (_HID, "TEST0003")
      Name (_STA, 0x08)
      Method (_INI) { INIC++ ORDR = Concatenate (ORDR, "B") }
      Device (KID1)
      {
        Name (_HID, "TEST0004")
        Method (_INI) { INIC++ ORDR = Concatenate (ORDR, "C") }
      }
    }

    // A device whose description is broken.
    Device (BAD0)
    {
      Name (_HID, "TEST0005")
      Method (_CRS) { Local0 = 0 Return (ToBuffer (8 / Local0)) }
    }

    // A device whose _DSD is malformed.
    Device (BADP)
    {
      Name (_HID, "TEST0006")
      Name (_DSD, Package ()
      {
        ToUUID ("daffd814-6eba-4d8c-8a91-bc9bbf4aa301"),
        Package () {"key-without-value"}
      })
    }
  }

  Method (T000) { Return (\_SB.PCI0._CRS) }
  Method (T001) { Return (\_SB.UAR0._CRS) }
  Method (T002) { Return (\_SB.HPET._CRS ()) }
  Method (T003) { Return (\_SB.VIO0._CRS) }
  Method (T004) { Return (\_SB.PCI0._HID) }
  Method (T005) { Return (\_SB.VIO0.PAIR (6, 7)) }
  Method (T006) { Return (DerefOf (DerefOf (\_SB.PCI0._PRT [1]) [3])) }
  Method (T007) { Return (SizeOf (\_SB.VIO0._PR0)) }
  Method (T008) { Return (ORDR) }
  Method (T009) { Return (INIC) }
}
