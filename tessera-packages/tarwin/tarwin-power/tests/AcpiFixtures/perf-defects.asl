// Processors whose performance objects are each wrong in one way. One table
// holds them all: only the processors asked for are read.
DefinitionBlock ("", "DSDT", 2, "TARWIN", "PERFBAD", 1)
{
    Scope (\_SB)
    {
        // UID 0: a state of five fields
        Device (P000)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 0)
            Name (XPSS, Package () { Package () { 3000, 35000, 10, 10, 1 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
        }
        // UID 1: a state of no frequency
        Device (P001)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 1)
            Name (XPSS, Package () { Package () { 0, 35000, 10, 10, 1, 1 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
        }
        // UID 2: one frequency twice
        Device (P002)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 2)
            Name (XPSS, Package () { Package () { 3000, 35000, 10, 10, 1, 1 }, Package () { 2000, 20000, 10, 10, 2, 2 }, Package () { 3000, 30000, 10, 10, 3, 3 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
        }
        // UID 3: states without control registers
        Device (P003)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 3)
            Name (XPSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
        }
        // UID 4: one control register
        Device (P004)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 4)
            Name (XPSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
        }
        // UID 5: the evaluation fails
        Device (P005)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 5)
            Method (_PSS, 0, NotSerialized)
            {
                Local0 = 0
                Local1 = 1 / Local0
                Return (Local1)
            }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
        }
        // UID 6: a domain entry of another length
        Device (P006)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 6)
            Name (XPSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
            Name (XPSD, Package () { Package () { 4, 0, 6, 0xFD } })
            Method (_PSD, 0, NotSerialized) { Return (XPSD) }
        }
        // UID 7: a coordination type ACPI does not define
        Device (P007)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 7)
            Name (XPSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
            Name (XPSD, Package () { Package () { 5, 0, 6, 0x10, 1 } })
            Method (_PSD, 0, NotSerialized) { Return (XPSD) }
        }
        // UID 8: domain 7 coordinated one way
        Device (P008)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 8)
            Name (XPSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
            Name (XPSD, Package () { Package () { 5, 0, 7, 0xFD, 2 } })
            Method (_PSD, 0, NotSerialized) { Return (XPSD) }
        }
        // UID 9: domain 7 coordinated another
        Device (P009)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 9)
            Name (XPSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
            Name (XPSD, Package () { Package () { 5, 0, 7, 0xFC, 2 } })
            Method (_PSD, 0, NotSerialized) { Return (XPSD) }
        }
        // UID 10: domain 8, of one processor
        Device (P010)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 10)
            Name (XPSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
            Name (XPSD, Package () { Package () { 5, 0, 8, 0xFD, 1 } })
            Method (_PSD, 0, NotSerialized) { Return (XPSD) }
        }
        // UID 11: domain 8 again
        Device (P011)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 11)
            Name (XPSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
            Name (XPSD, Package () { Package () { 5, 0, 8, 0xFD, 1 } })
            Method (_PSD, 0, NotSerialized) { Return (XPSD) }
        }
        // UID 12: an entry count that is not the number of entries
        Device (P012)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 12)
            Name (XCPC, Package () { 21, 3, 300, 200, 100, 50, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x774, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x771, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x772, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE7, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE8, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x770, 4) }, 0, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, 800, 2400 })
            Method (_CPC, 0, NotSerialized) { Return (XCPC) }
        }
        // UID 13: a revision the kernel does not know
        Device (P013)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 13)
            Name (XCPC, Package () { 23, 4, 300, 200, 100, 50, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x774, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x771, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x772, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE7, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE8, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x770, 4) }, 0, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, 800, 2400 })
            Method (_CPC, 0, NotSerialized) { Return (XCPC) }
        }
        // UID 14: no highest performance
        Device (P014)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 14)
            Name (XCPC, Package () { 23, 3, 0, 200, 100, 50, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x774, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x771, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x772, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE7, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE8, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x770, 4) }, 0, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, 800, 2400 })
            Method (_CPC, 0, NotSerialized) { Return (XCPC) }
        }
        // UID 15: nominal above highest
        Device (P015)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 15)
            Name (XCPC, Package () { 23, 3, 100, 200, 50, 10, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x774, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x771, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x772, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE7, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE8, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x770, 4) }, 0, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, 800, 2400 })
            Method (_CPC, 0, NotSerialized) { Return (XCPC) }
        }
        // UID 16: no delivered counter
        Device (P016)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 16)
            Name (XCPC, Package () { 23, 3, 300, 200, 100, 50, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x774, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x771, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x772, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE7, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x770, 4) }, 0, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, 800, 2400 })
            Method (_CPC, 0, NotSerialized) { Return (XCPC) }
        }
        // UID 17: no states
        Device (P017)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 17)
            Name (XPSS, Package () {})
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
        }
        // UID 18: a field wider than 32 bits
        Device (P018)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 18)
            Name (XPSS, Package () { Package () { 3000, 0x100000000, 10, 10, 1, 1 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
        }
        // UID 19: an entry that is neither a number nor a register
        Device (P019)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 19)
            Name (XCPC, Package () { 23, 3, 300, 200, 100, 50, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x774, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x771, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x772, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE7, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE8, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x770, 4) }, 0, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, "slow", 2400 })
            Method (_CPC, 0, NotSerialized) { Return (XCPC) }
        }
        // UID 20: a domain of no processors
        Device (P020)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 20)
            Name (XPSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
            Name (XPSD, Package () { Package () { 5, 0, 9, 0xFD, 0 } })
            Method (_PSD, 0, NotSerialized) { Return (XPSD) }
        }
        // UID 21: a control register that is no register descriptor
        Device (P021)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 21)
            Name (XPSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Method (_PSS, 0, NotSerialized) { Return (XPSS) }
            Name (XPCT, Package () { Buffer () { 1, 2, 3 }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PCT, 0, NotSerialized) { Return (XPCT) }
        }
    }
}
