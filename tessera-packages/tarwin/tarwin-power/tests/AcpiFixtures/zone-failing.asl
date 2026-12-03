DefinitionBlock ("", "DSDT", 2, "TARWIN", "TZFAIL", 1)
{
    Scope (\_TZ)
    {
        ThermalZone (TZ00)
        {
            Name (NONE, 0)
            Method (_TMP, 0, NotSerialized) { Return (3000 / NONE) }
            Method (_PSV, 0, NotSerialized) { Return (3000 / NONE) }
        }
    }
}
