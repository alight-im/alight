// PCI interrupt routing for the _PRT tests: a root whose table depends on
// the interrupt model \_PIC selected, hardwired entries, entries through
// interrupt link devices (configured, disabled, named before they are
// declared), a bridge with its own table, one without, and broken tables.
DefinitionBlock ("", "DSDT", 2, "TESSRA", "ROUTING", 1)
{
  Name (PICM, 0)
  Method (_PIC, 1) { PICM = Arg0 }

  Scope (\_SB)
  {
    Device (PCI0)
    {
      Name (_HID, EisaId ("PNP0A08"))
      Name (_CID, EisaId ("PNP0A03"))
      Method (_PRT)
      {
        If (PICM)
        {
          Return (Package ()
          {
            Package () {0x0001FFFF, 0, 0, 0x10},
            Package () {0x0001FFFF, 1, 0, 0x11},
            Package () {0x0002FFFF, 0, LNKA, 0},
            Package () {0x0002FFFF, 3, LNKC, 0},
            Package () {0x0003FFFF, 0, LNKB, 0},
            Package () {0x0005FFFF, 0, LNKC, 0},
            Package () {0x0005FFFF, 1, LNKC, 0},
            Package () {0x0004FFFF, 2, \_SB.LNKD, 1},
            // A second entry for a pin already routed: the first one holds.
            Package () {0x0001FFFF, 0, 0, 0x17},
            Package () {0x001FFFFF, 3, Zero, 0x2F},
          })
        }
        Return (Package ()
        {
          Package () {0x0001FFFF, 0, LNKA, 0},
        })
      }

      Device (BRG0)
      {
        Name (_ADR, 0x001C0000)
        Name (_PRT, Package ()
        {
          Package () {0x0000FFFF, 0, 0, 0x18},
          Package () {0x0000FFFF, 1, 0, 0x19},
        })
      }

      Device (BRG1)
      {
        Name (_ADR, 0x001D0000)
      }
    }

    Device (LNKA)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 1)
      Name (_CRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {11} })
    }

    // Disabled by firmware: it routes nothing until it is programmed.
    Device (LNKB)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 2)
      Name (_STA, 0x09)
      Name (_CRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {} })
    }

    Device (LNKC)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 3)
      Name (CALL, 0)
      Method (_CRS)
      {
        CALL++
        Return (ResourceTemplate () { Interrupt (ResourceConsumer, Level, ActiveHigh, Shared, , , ) {0x30} })
      }
    }

    Device (LNKD)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 4)
      Name (_CRS, ResourceTemplate ()
      {
        Interrupt (ResourceConsumer, Level, ActiveLow, Shared, , , ) {0x31, 0x32}
      })
    }

    // Tables no bridge may be routed from.
    Device (BAD0)
    {
      Name (_HID, "TEST0010")
      Name (_PRT, Package () { Package () {0x0001FFFF, 4, 0, 0x10} })
    }
    Device (BAD1)
    {
      Name (_HID, "TEST0011")
      Name (SHRT, Package () { Package () {0x0001FFFF, 0, 0} })
      Method (_PRT) { Return (SHRT) }
    }
    Device (BAD2)
    {
      Name (_HID, "TEST0012")
      Name (_PRT, Package () { Package () {0x0001FFFF, 0, LNKD, 2} })
    }
    Device (BAD3)
    {
      Name (_HID, "TEST0013")
      Method (_PRT) { Local0 = 0 Local1 = 8 / Local0 Return (Package () { Package () {0x0001FFFF, 0, 0, 0x10} }) }
    }
    Device (BAD4)
    {
      Name (_HID, "TEST0014")
      Name (_PRT, Package () { Package () {0x0001FFFF, 0, BAD0, 0} })
    }
  }

  Method (T000) { \_PIC (1) Local0 = \_SB.PCI0._PRT () Return (DerefOf (DerefOf (Local0 [1]) [3])) }
  Method (T001) { \_PIC (0) Return (SizeOf (\_SB.PCI0._PRT ())) }
  Method (T002) { Return (\_SB.LNKC._CRS ()) }
  Method (T003) { Return (\_SB.LNKD._CRS) }
}
