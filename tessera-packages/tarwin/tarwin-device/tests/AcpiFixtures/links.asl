// Interrupt link devices the kernel has to program: links firmware left
// disabled that offer legacy lines or global system interrupts, one that
// ignores the setting, one that offers nothing, one already enabled, one
// that sets something else and one whose _SRS fails.
DefinitionBlock ("", "DSDT", 2, "TESSRA", "LINKS", 1)
{
  Scope (\_SB)
  {
    Device (PCI0)
    {
      Name (_HID, EisaId ("PNP0A08"))
      Name (_PRT, Package ()
      {
        Package () {0x0001FFFF, 0, LNKA, 0},
        Package () {0x0001FFFF, 1, LNKB, 0},
        Package () {0x0002FFFF, 0, LNKA, 0},
        Package () {0x0002FFFF, 1, 0, 5},
        Package () {0x0003FFFF, 0, LNKX, 0},
        Package () {0x0004FFFF, 0, LNKF, 0},
        Package () {0x0005FFFF, 0, LNKN, 0},
        Package () {0x0006FFFF, 0, LNKE, 0},
        Package () {0x0007FFFF, 0, LNKW, 0},
      })
    }

    Device (PCI1)
    {
      Name (_HID, EisaId ("PNP0A08"))
      Name (_UID, 1)
      Name (_PRT, Package () { Package () {0x0001FFFF, 0, LNKC, 0} })
    }

    // The table is wrong after its first entry: nothing may be set.
    Device (BAD0)
    {
      Name (_HID, "TEST0020")
      Name (_PRT, Package ()
      {
        Package () {0x0001FFFF, 0, LNKD, 0},
        Package () {0x0001FFFF, 4, 0, 0x10},
      })
    }

    // A disabled link has no second interrupt to name.
    Device (BAD2)
    {
      Name (_HID, "TEST0022")
      Name (_PRT, Package ()
      {
        Package () {0x0001FFFF, 0, LNKD, 0},
        Package () {0x0002FFFF, 0, LNKD, 1},
      })
    }

    // A link whose _SRS fails.
    Device (BAD1)
    {
      Name (_HID, "TEST0021")
      Name (_PRT, Package () { Package () {0x0001FFFF, 0, LNKZ, 0} })
    }

    Device (LNKA)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 1)
      Name (LINE, 0)
      Name (SETS, 0)
      Name (_PRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {5, 10, 11} })
      Method (_STA) { If (LINE) { Return (0x0B) } Return (0x09) }
      Method (_CRS)
      {
        Local0 = ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {} }
        CreateWordField (Local0, 1, MASK)
        If (LINE) { MASK = 1 << LINE }
        Return (Local0)
      }
      Method (_SRS, 1)
      {
        CreateWordField (Arg0, 1, MASK)
        FindSetRightBit (MASK, Local0)
        LINE = Local0 - 1
        SETS++
      }
      Method (_DIS) { LINE = 0 }
    }

    Device (LNKB)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 2)
      Name (LINE, 0)
      Name (SETS, 0)
      Name (_PRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {5, 10, 11} })
      Method (_STA) { If (LINE) { Return (0x0B) } Return (0x09) }
      Method (_CRS)
      {
        Local0 = ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {} }
        CreateWordField (Local0, 1, MASK)
        If (LINE) { MASK = 1 << LINE }
        Return (Local0)
      }
      Method (_SRS, 1)
      {
        CreateWordField (Arg0, 1, MASK)
        FindSetRightBit (MASK, Local0)
        LINE = Local0 - 1
        SETS++
      }
      Method (_DIS) { LINE = 0 }
    }

    Device (LNKC)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 3)
      Name (LINE, 0)
      Name (SETS, 0)
      Name (_PRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {5, 10, 11} })
      Method (_STA) { If (LINE) { Return (0x0B) } Return (0x09) }
      Method (_CRS)
      {
        Local0 = ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {} }
        CreateWordField (Local0, 1, MASK)
        If (LINE) { MASK = 1 << LINE }
        Return (Local0)
      }
      Method (_SRS, 1)
      {
        CreateWordField (Arg0, 1, MASK)
        FindSetRightBit (MASK, Local0)
        LINE = Local0 - 1
        SETS++
      }
      Method (_DIS) { LINE = 0 }
    }

    Device (LNKD)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 4)
      Name (LINE, 0)
      Name (SETS, 0)
      Name (_PRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {5, 10, 11} })
      Method (_STA) { If (LINE) { Return (0x0B) } Return (0x09) }
      Method (_CRS)
      {
        Local0 = ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {} }
        CreateWordField (Local0, 1, MASK)
        If (LINE) { MASK = 1 << LINE }
        Return (Local0)
      }
      Method (_SRS, 1)
      {
        CreateWordField (Arg0, 1, MASK)
        FindSetRightBit (MASK, Local0)
        LINE = Local0 - 1
        SETS++
      }
      Method (_DIS) { LINE = 0 }
    }

    Device (LNKW)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 5)
      Name (LINE, 0)
      Name (SETS, 0)
      Name (_PRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {3, 4} })
      Method (_STA) { If (LINE) { Return (0x0B) } Return (0x09) }
      Method (_CRS)
      {
        Local0 = ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {} }
        CreateWordField (Local0, 1, MASK)
        If (LINE) { MASK = 1 << LINE }
        Return (Local0)
      }
      Method (_SRS, 1)
      {
        CreateWordField (Arg0, 1, MASK)
        FindSetRightBit (MASK, Local0)
        LINE = 7
        SETS++
      }
      Method (_DIS) { LINE = 0 }
    }

    Device (LNKZ)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 6)
      Name (LINE, 0)
      Name (SETS, 0)
      Name (_PRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {5} })
      Method (_STA) { If (LINE) { Return (0x0B) } Return (0x09) }
      Method (_CRS)
      {
        Local0 = ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {} }
        CreateWordField (Local0, 1, MASK)
        If (LINE) { MASK = 1 << LINE }
        Return (Local0)
      }
      Method (_SRS, 1)
      {
        CreateWordField (Arg0, 1, MASK)
        FindSetRightBit (MASK, Local0)
        Local1 = 0 LINE = Local0 / Local1
        SETS++
      }
      Method (_DIS) { LINE = 0 }
    }

    Device (LNKX)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 7)
      Name (GSI, 0)
      Name (_PRS, ResourceTemplate ()
      {
        Interrupt (ResourceConsumer, Level, ActiveHigh, Shared, , , ) {0x14, 0x15, 0x16}
      })
      Method (_STA) { If (GSI) { Return (0x0B) } Return (0x09) }
      Method (_CRS)
      {
        Local0 = ResourceTemplate () { Interrupt (ResourceConsumer, Level, ActiveHigh, Shared, , , ) {0} }
        CreateDWordField (Local0, 5, NUMB)
        NUMB = GSI
        Return (Local0)
      }
      Method (_SRS, 1)
      {
        CreateDWordField (Arg0, 5, NUMB)
        GSI = NUMB
      }
      Method (_DIS) { GSI = 0 }
    }

    // Accepts a setting and stays disabled.
    Device (LNKF)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 8)
      Name (_STA, 0x09)
      Name (_PRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {5} })
      Name (_CRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {} })
      Method (_SRS, 1) { }
    }

    // Offers nothing.
    Device (LNKN)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 9)
      Name (SETS, 0)
      Name (_STA, 0x09)
      Name (_CRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {} })
      Method (_SRS, 1) { SETS++ }
    }

    // Enabled by firmware.
    Device (LNKE)
    {
      Name (_HID, EisaId ("PNP0C0F"))
      Name (_UID, 10)
      Name (SETS, 0)
      Name (_PRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {5, 10, 11} })
      Name (_CRS, ResourceTemplate () { IRQ (Level, ActiveLow, Shared) {11} })
      Method (_SRS, 1) { SETS++ }
    }
  }

  Method (T000)
  {
    \_SB.LNKA._SRS (Buffer () {0x23, 0x00, 0x04, 0x18, 0x79, 0x00})
    Return (\_SB.LNKA._CRS ())
  }
  Method (T001) { Return (\_SB.LNKA._STA ()) }
  Method (T002) { \_SB.LNKA._DIS () Return (\_SB.LNKA._STA ()) }
  Method (T003) { Return (\_SB.LNKA.SETS) }
  Method (T004)
  {
    \_SB.LNKX._SRS (Buffer () {0x89, 0x06, 0x00, 0x09, 0x01, 0x15, 0x00, 0x00, 0x00, 0x79, 0x00})
    Return (\_SB.LNKX._CRS ())
  }
  Method (T005) { \_SB.LNKX._DIS () Return (\_SB.LNKX._STA ()) }
  Method (T006) { Return (\_SB.LNKA._PRS) }
  Method (T007) { Return (\_SB.LNKX._PRS) }
}
