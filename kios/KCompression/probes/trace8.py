import lldb

FILE_ROWLOOP = 0x191772704
FILE_ENTRY = 0x191771f68

def __lldb_init_module(debugger, internal_dict):
    target = debugger.GetSelectedTarget()
    bp = target.BreakpointCreateByName("lzbitmap_decode")
    debugger.HandleCommand("run")
    process = target.GetProcess()
    thread = process.GetSelectedThread()
    slide = thread.GetFrameAtIndex(0).GetPC() - FILE_ENTRY
    bp2 = target.BreakpointCreateByAddress(FILE_ROWLOOP + slide)
    process.Continue()
    out = []
    if process.GetState() == lldb.eStateStopped:
        frame = process.GetSelectedThread().GetFrameAtIndex(0)
        def rv(r): return frame.FindRegister(r).GetValueAsUnsigned()
        x19, x24, x22, x23, x25, x10 = rv("x19"), rv("x24"), rv("x22"), rv("x23"), rv("x25"), rv("x10")
        err = lldb.SBError()
        t1 = process.ReadMemory(x19, 64, err)
        t2 = process.ReadMemory(x24, 64, err)
        out.append(f"x19(t1)={x19:x} x24(t2)={x24:x} x22={x22:x} x25(pool)={x25:x} x10(distcur)={x10:x}")
        if err.Success():
            out.append(f"table1: {t1.hex()}")
            out.append(f"table2: {t2.hex()}")
        else:
            out.append(f"err {err}")
        # read literal pool first bytes
        err2 = lldb.SBError()
        poolmem = process.ReadMemory(x25, 24, err2)
        out.append(f"pool@x25: {poolmem.hex() if poolmem else None}")
        # read distance stream region at x10
        err3 = lldb.SBError()
        distmem = process.ReadMemory(x10, 16, err3)
        out.append(f"diststream@x10: {distmem.hex() if distmem else None}")
    text = "\n".join(out)
    print(text)
    with open("/tmp/lzbtrace/trace8_cur.txt", "w") as f:
        f.write(text + "\n")
    debugger.HandleCommand("quit")
