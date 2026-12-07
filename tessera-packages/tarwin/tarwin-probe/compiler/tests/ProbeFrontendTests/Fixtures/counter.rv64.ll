; ModuleID = '/tmp/tarwin-probe-DCC046CD-ED88-490C-83DA-919758A0565D'
source_filename = "/tmp/tarwin-probe-DCC046CD-ED88-490C-83DA-919758A0565D"
target datalayout = "e-m:e-p:64:64-i64:64-i128:128-n32:64-S128"
target triple = "riscv64-none-none-eabi"

%TSi = type <{ i64 }>
%Ts6UInt64V = type <{ i64 }>

@"$es16_emptyBoxStorageSi_Sitvp" = linkonce_odr protected global <{ %TSi, %TSi }> <{ %TSi zeroinitializer, %TSi <{ i64 -1 }> }>, align 8
@_swift1_autolink_entries = private constant [0 x i8] zeroinitializer, section ".swift1_autolink_entries", no_sanitize_address, align 8
@llvm.used = appending global [2 x ptr] [ptr @_swift1_autolink_entries, ptr @_swift_exceptionPersonality], section "llvm.metadata"

; Function Attrs: mustprogress nofree norecurse nosync nounwind willreturn memory(argmem: read)
define protected i64 @"$e5probe12ProbeContextVys6UInt64VSicig"(i64 %0, ptr readonly captures(none) %1) local_unnamed_addr #0 {
entry:
  %2 = getelementptr inbounds %Ts6UInt64V, ptr %1, i64 %0
  %3 = load i64, ptr %2, align 8
  ret i64 %3
}

; Function Attrs: nounwind
define protected i64 @"$e5probe12ProbeContextV6packet2at5widths6UInt64VAH_AHtF"(i64 %0, i64 %1, ptr readnone captures(none) %2) local_unnamed_addr #1 {
entry:
  %3 = tail call i64 @tarwin_probe_packet_read(i64 %0, i64 %1)
  ret i64 %3
}

; Function Attrs: nounwind
declare i64 @tarwin_probe_packet_read(i64, i64) local_unnamed_addr #1

; Function Attrs: mustprogress nofree norecurse nosync nounwind willreturn memory(none)
define protected noundef i64 @"$e5probe12ProbeVerdictV4noneACvgZ"() local_unnamed_addr #2 {
entry:
  ret i64 0
}

; Function Attrs: mustprogress nofree norecurse nosync nounwind willreturn memory(none)
define protected noundef i64 @"$e5probe12ProbeVerdictV4passACvgZ"() local_unnamed_addr #2 {
entry:
  ret i64 1
}

; Function Attrs: mustprogress nofree norecurse nosync nounwind willreturn memory(none)
define protected noundef i64 @"$e5probe12ProbeVerdictV4dropACvgZ"() local_unnamed_addr #2 {
entry:
  ret i64 2
}

; Function Attrs: mustprogress nofree norecurse nosync nounwind willreturn memory(none)
define protected range(i64 3, -252) i64 @"$e5probe12ProbeVerdictV8redirectyACs6UInt64VFZ"(i64 %0) local_unnamed_addr #2 {
entry:
  %1 = shl i64 %0, 8
  %2 = or disjoint i64 %1, 3
  ret i64 %2
}

; Function Attrs: mustprogress nofree norecurse nosync nounwind willreturn memory(none)
define protected range(i64 4, -248) i64 @"$e5probe12ProbeVerdictV4markyACs6UInt64VFZ"(i64 %0) local_unnamed_addr #2 {
entry:
  %1 = shl i64 %0, 8
  %2 = or disjoint i64 %1, 4
  ret i64 %2
}

; Function Attrs: mustprogress nofree norecurse nosync nounwind willreturn memory(none)
define protected i64 @"$e5probe13ProbeArrayMapVyACs6UInt64VcfC"(i64 returned %0) local_unnamed_addr #2 {
entry:
  ret i64 %0
}

; Function Attrs: nounwind
define protected i64 @"$e5probe13ProbeArrayMapV4load_6offsets6UInt64VAG_AGtF"(i64 %0, i64 %1, i64 %2) local_unnamed_addr #1 {
entry:
  %3 = tail call i64 @tarwin_probe_map_load(i64 %2, i64 %0, i64 %1, i64 8)
  ret i64 %3
}

; Function Attrs: nounwind
declare i64 @tarwin_probe_map_load(i64, i64, i64, i64) local_unnamed_addr #1

; Function Attrs: nounwind
define protected void @"$e5probe13ProbeArrayMapV5store_6offset_ys6UInt64V_A2GtF"(i64 %0, i64 %1, i64 %2, i64 %3) local_unnamed_addr #1 {
entry:
  tail call void @tarwin_probe_map_store(i64 %3, i64 %0, i64 %1, i64 8, i64 %2)
  ret void
}

; Function Attrs: nounwind
declare void @tarwin_probe_map_store(i64, i64, i64, i64, i64) local_unnamed_addr #1

; Function Attrs: mustprogress nofree norecurse nosync nounwind willreturn memory(none)
define protected i64 @"$e5probe12ProbeHashMapVyACs6UInt64VcfC"(i64 returned %0) local_unnamed_addr #2 {
entry:
  ret i64 %0
}

; Function Attrs: nounwind
define protected i64 @"$e5probe12ProbeHashMapV6lookup_7missings6UInt64VAG_AGtF"(i64 %0, i64 %1, i64 %2) local_unnamed_addr #1 {
entry:
  %3 = tail call i64 @tarwin_probe_hash_lookup(i64 %2, i64 %0, i64 %1)
  ret i64 %3
}

; Function Attrs: nounwind
declare i64 @tarwin_probe_hash_lookup(i64, i64, i64) local_unnamed_addr #1

; Function Attrs: nounwind
define protected i1 @"$e5probe12ProbeHashMapV6insertySbs6UInt64V_AFtF"(i64 %0, i64 %1, i64 %2) local_unnamed_addr #1 {
entry:
  %3 = tail call i64 @tarwin_probe_hash_insert(i64 %2, i64 %0, i64 %1)
  %4 = icmp ne i64 %3, 0
  ret i1 %4
}

; Function Attrs: nounwind
declare i64 @tarwin_probe_hash_insert(i64, i64, i64) local_unnamed_addr #1

; Function Attrs: nounwind
define protected i1 @"$e5probe12ProbeHashMapV5eraseySbs6UInt64VF"(i64 %0, i64 %1) local_unnamed_addr #1 {
entry:
  %2 = tail call i64 @tarwin_probe_hash_erase(i64 %1, i64 %0)
  %3 = icmp ne i64 %2, 0
  ret i1 %3
}

; Function Attrs: nounwind
declare i64 @tarwin_probe_hash_erase(i64, i64) local_unnamed_addr #1

; Function Attrs: mustprogress nofree norecurse nosync nounwind willreturn memory(none)
define protected i64 @"$e5probe9ProbeRingVyACs6UInt64VcfC"(i64 returned %0) local_unnamed_addr #2 {
entry:
  ret i64 %0
}

; Function Attrs: nounwind
define protected i1 @"$e5probe9ProbeRingV4emitySbs6UInt64VF"(i64 %0, i64 %1) local_unnamed_addr #1 {
entry:
  %2 = tail call i64 @tarwin_probe_ring_emit(i64 %1, i64 1, i64 %0, i64 0, i64 0, i64 0)
  %3 = icmp ne i64 %2, 0
  ret i1 %3
}

; Function Attrs: nounwind
declare i64 @tarwin_probe_ring_emit(i64, i64, i64, i64, i64, i64) local_unnamed_addr #1

; Function Attrs: nounwind
define protected i1 @"$e5probe9ProbeRingV4emitySbs6UInt64V_AFtF"(i64 %0, i64 %1, i64 %2) local_unnamed_addr #1 {
entry:
  %3 = tail call i64 @tarwin_probe_ring_emit(i64 %2, i64 2, i64 %0, i64 %1, i64 0, i64 0)
  %4 = icmp ne i64 %3, 0
  ret i1 %4
}

; Function Attrs: nounwind
define protected i1 @"$e5probe9ProbeRingV4emitySbs6UInt64V_A2FtF"(i64 %0, i64 %1, i64 %2, i64 %3) local_unnamed_addr #1 {
entry:
  %4 = tail call i64 @tarwin_probe_ring_emit(i64 %3, i64 3, i64 %0, i64 %1, i64 %2, i64 0)
  %5 = icmp ne i64 %4, 0
  ret i1 %5
}

; Function Attrs: nounwind
define protected i1 @"$e5probe9ProbeRingV4emitySbs6UInt64V_A3FtF"(i64 %0, i64 %1, i64 %2, i64 %3, i64 %4) local_unnamed_addr #1 {
entry:
  %5 = tail call i64 @tarwin_probe_ring_emit(i64 %4, i64 4, i64 %0, i64 %1, i64 %2, i64 %3)
  %6 = icmp ne i64 %5, 0
  ret i1 %6
}

; Function Attrs: nounwind
define protected noundef i64 @tarwin_probe_entry(ptr readonly captures(none) %0) local_unnamed_addr #1 {
entry:
  %1 = tail call i64 @"$e5probeAAyAA12ProbeVerdictVAA0B7ContextVF"(ptr %0) #7
  ret i64 0
}

; Function Attrs: nounwind
define protected noundef i64 @"$e5probe16tarwinProbeEntryys6UInt64VSPyADGF"(ptr readonly captures(none) %0) local_unnamed_addr #1 {
entry:
  %1 = tail call i64 @"$e5probeAAyAA12ProbeVerdictVAA0B7ContextVF"(ptr %0)
  ret i64 0
}

; Function Attrs: nounwind
define protected noundef i64 @"$e5probeAAyAA12ProbeVerdictVAA0B7ContextVF"(ptr readonly captures(none) %0) local_unnamed_addr #1 {
entry:
  %1 = load i64, ptr %0, align 8
  %2 = getelementptr inbounds nuw i8, ptr %0, i64 8
  %3 = load i64, ptr %2, align 8
  %. = tail call i64 @llvm.umin.i64(i64 %3, i64 3)
  %.not = icmp eq i64 %3, 0
  br i1 %.not, label %.loopexit, label %.preheader.preheader

.preheader.preheader:                             ; preds = %entry
  %invariant.gep = getelementptr inbounds nuw i8, ptr %0, i64 16
  br label %4

4:                                                ; preds = %4, %.preheader.preheader
  %5 = phi i64 [ %8, %4 ], [ 0, %.preheader.preheader ]
  %6 = phi i64 [ %9, %4 ], [ 0, %.preheader.preheader ]
  %gep = getelementptr inbounds nuw %Ts6UInt64V, ptr %invariant.gep, i64 %6
  %7 = load i64, ptr %gep, align 8
  %8 = add i64 %7, %5
  %9 = add nuw nsw i64 %6, 1
  %exitcond.not = icmp eq i64 %9, %.
  br i1 %exitcond.not, label %.loopexit, label %4

.loopexit:                                        ; preds = %4, %entry
  %10 = phi i64 [ 0, %entry ], [ %8, %4 ]
  br label %11

11:                                               ; preds = %11, %.loopexit
  %12 = phi i64 [ 0, %.loopexit ], [ %13, %11 ]
  %13 = add nuw nsw i64 %12, 1
  %14 = and i64 %12, 63
  %15 = tail call i64 @tarwin_probe_map_load(i64 0, i64 %14, i64 0, i64 8)
  %16 = add i64 %15, %10
  tail call void @tarwin_probe_map_store(i64 0, i64 %14, i64 0, i64 8, i64 %16)
  %17 = icmp eq i64 %13, 200
  br i1 %17, label %18, label %11

18:                                               ; preds = %11
  %19 = and i64 %1, 63
  %20 = tail call i64 @tarwin_probe_map_load(i64 0, i64 %19, i64 0, i64 8)
  %21 = add i64 %20, 1
  tail call void @tarwin_probe_map_store(i64 0, i64 %19, i64 0, i64 8, i64 %21)
  %22 = icmp samesign ult i64 %19, 10
  br i1 %22, label %23, label %27

23:                                               ; preds = %18
  %24 = tail call i64 @tarwin_probe_hash_lookup(i64 2, i64 %1, i64 0)
  %25 = add i64 %24, %10
  %26 = tail call i64 @tarwin_probe_hash_insert(i64 2, i64 %1, i64 %25)
  br label %27

27:                                               ; preds = %18, %23
  %28 = icmp ugt i64 %10, 100
  br i1 %28, label %29, label %31

29:                                               ; preds = %27
  %30 = tail call i64 @tarwin_probe_ring_emit(i64 1, i64 2, i64 %1, i64 %10, i64 0, i64 0)
  br label %31

31:                                               ; preds = %27, %29
  ret i64 0
}

; Function Attrs: cold noreturn nounwind memory(inaccessiblemem: write)
declare void @llvm.trap() #3

; Function Attrs: nounwind
define weak_odr protected ptr @swift_allocEmptyBox() local_unnamed_addr #1 {
entry:
  %.not = icmp sgt i64 ptrtoint (ptr @"$es16_emptyBoxStorageSi_Sitvp" to i64), -1
  br i1 %.not, label %0, label %6

0:                                                ; preds = %entry
  %1 = load atomic i64, ptr getelementptr inbounds nuw (i8, ptr @"$es16_emptyBoxStorageSi_Sitvp", i64 8) monotonic, align 8
  %2 = and i64 %1, 9223372036854775807
  %3 = icmp eq i64 %2, 9223372036854775807
  br i1 %3, label %6, label %4

4:                                                ; preds = %0
  %5 = atomicrmw add ptr getelementptr inbounds nuw (i8, ptr @"$es16_emptyBoxStorageSi_Sitvp", i64 8), i64 1 monotonic, align 8
  br label %6

6:                                                ; preds = %entry, %0, %4
  ret ptr @"$es16_emptyBoxStorageSi_Sitvp"
}

; Function Attrs: nounwind
define weak_odr protected ptr @swift_initStackObject(ptr %0, ptr %1) local_unnamed_addr #1 {
entry:
  store ptr %0, ptr %1, align 8, !tbaa !9
  %.refcount = getelementptr inbounds nuw i8, ptr %1, i64 8
  store i64 -9223372036854775807, ptr %.refcount, align 8
  ret ptr %1
}

; Function Attrs: nounwind
define weak_odr protected ptr @swift_initStaticObject(ptr %0, ptr %1) local_unnamed_addr #1 {
entry:
  store ptr %0, ptr %1, align 8, !tbaa !9
  %.refcount = getelementptr inbounds nuw i8, ptr %1, i64 8
  store i64 -1, ptr %.refcount, align 8
  ret ptr %1
}

; Function Attrs: nounwind
define weak_odr protected void @swift_willThrow(ptr swiftself %0, ptr noalias captures(none) dereferenceable(8) %1) local_unnamed_addr #1 {
entry:
  ret void
}

; Function Attrs: nounwind
define weak_odr protected void @swift_errorInMain(ptr %0) local_unnamed_addr #1 {
entry:
  tail call void @llvm.trap() #8
  unreachable
}

; Function Attrs: nounwind
define weak_odr protected ptr @swift_retain_n(ptr %0, i32 zeroext %1) local_unnamed_addr #1 {
entry:
  %or.cond.not = icmp sgt ptr %0, null
  br i1 %or.cond.not, label %2, label %10

2:                                                ; preds = %entry
  %3 = getelementptr inbounds nuw i8, ptr %0, i64 8
  %4 = load atomic i64, ptr %3 monotonic, align 8
  %5 = and i64 %4, 9223372036854775807
  %6 = icmp eq i64 %5, 9223372036854775807
  br i1 %6, label %10, label %7

7:                                                ; preds = %2
  %8 = zext i32 %1 to i64
  %9 = atomicrmw add ptr %3, i64 %8 monotonic, align 8
  br label %10

10:                                               ; preds = %entry, %2, %7
  ret ptr %0
}

; Function Attrs: nounwind
define weak_odr protected void @swift_setDeallocating(ptr %0) local_unnamed_addr #1 {
entry:
  ret void
}

; Function Attrs: nounwind
define weak_odr protected ptr @swift_bridgeObjectRetain_n(ptr %0, i32 zeroext %1) local_unnamed_addr #1 {
entry:
  %2 = ptrtoint ptr %0 to i64
  %3 = and i64 %2, -8070450532247928840
  %4 = inttoptr i64 %3 to ptr
  %5 = icmp eq i64 %3, 0
  %6 = icmp slt ptr %0, null
  %or.cond = or i1 %6, %5
  br i1 %or.cond, label %15, label %7

7:                                                ; preds = %entry
  %8 = getelementptr inbounds nuw i8, ptr %4, i64 8
  %9 = load atomic i64, ptr %8 monotonic, align 8
  %10 = and i64 %9, 9223372036854775807
  %11 = icmp eq i64 %10, 9223372036854775807
  br i1 %11, label %15, label %12

12:                                               ; preds = %7
  %13 = zext i32 %1 to i64
  %14 = atomicrmw add ptr %8, i64 %13 monotonic, align 8
  br label %15

15:                                               ; preds = %entry, %7, %12
  ret ptr %4
}

; Function Attrs: nounwind
define weak_odr protected ptr @swift_bridgeObjectRetain(ptr %0) local_unnamed_addr #1 {
entry:
  %1 = ptrtoint ptr %0 to i64
  %2 = and i64 %1, -8070450532247928840
  %3 = inttoptr i64 %2 to ptr
  %4 = icmp eq i64 %2, 0
  %5 = icmp slt ptr %0, null
  %or.cond = or i1 %5, %4
  br i1 %or.cond, label %13, label %6

6:                                                ; preds = %entry
  %7 = getelementptr inbounds nuw i8, ptr %3, i64 8
  %8 = load atomic i64, ptr %7 monotonic, align 8
  %9 = and i64 %8, 9223372036854775807
  %10 = icmp eq i64 %9, 9223372036854775807
  br i1 %10, label %13, label %11

11:                                               ; preds = %6
  %12 = atomicrmw add ptr %7, i64 1 monotonic, align 8
  br label %13

13:                                               ; preds = %entry, %6, %11
  ret ptr %3
}

; Function Attrs: nounwind
define private ptr @0(ptr %0) local_unnamed_addr #1 {
entry:
  %or.cond.not = icmp sgt ptr %0, null
  br i1 %or.cond.not, label %1, label %8

1:                                                ; preds = %entry
  %2 = getelementptr inbounds nuw i8, ptr %0, i64 8
  %3 = load atomic i64, ptr %2 monotonic, align 8
  %4 = and i64 %3, 9223372036854775807
  %5 = icmp eq i64 %4, 9223372036854775807
  br i1 %5, label %8, label %6

6:                                                ; preds = %1
  %7 = atomicrmw add ptr %2, i64 1 monotonic, align 8
  br label %8

8:                                                ; preds = %entry, %1, %6
  ret ptr %0
}

; Function Attrs: nounwind
define weak_odr protected zeroext i1 @swift_isUniquelyReferenced_native(ptr %0) local_unnamed_addr #1 {
entry:
  %or.cond.not = icmp sgt ptr %0, null
  br i1 %or.cond.not, label %1, label %5

1:                                                ; preds = %entry
  %2 = getelementptr inbounds nuw i8, ptr %0, i64 8
  %3 = load atomic i64, ptr %2 acquire, align 8
  %4 = icmp eq i64 %3, 1
  br label %5

5:                                                ; preds = %entry, %1
  %6 = phi i1 [ %4, %1 ], [ false, %entry ]
  ret i1 %6
}

; Function Attrs: nounwind
define weak_odr protected zeroext i1 @swift_isUniquelyReferenced_nonNull_native(ptr %0) local_unnamed_addr #1 {
entry:
  %1 = getelementptr inbounds nuw i8, ptr %0, i64 8
  %2 = load atomic i64, ptr %1 acquire, align 8
  %3 = icmp eq i64 %2, 1
  ret i1 %3
}

; Function Attrs: nounwind
define weak_odr protected zeroext i1 @swift_isEscapingClosureAtFileLocation(ptr %0, ptr %1, i32 signext %2, i32 signext %3, i32 signext %4, i32 zeroext %5) local_unnamed_addr #1 {
entry:
  %6 = icmp eq ptr %0, null
  br i1 %6, label %11, label %7

7:                                                ; preds = %entry
  %.not = icmp sgt ptr %0, inttoptr (i64 -1 to ptr)
  br i1 %.not, label %8, label %12, !prof !14

8:                                                ; preds = %7
  %9 = getelementptr inbounds nuw i8, ptr %0, i64 8
  %10 = load atomic i64, ptr %9 acquire, align 8
  %.not1 = icmp eq i64 %10, 1
  br i1 %.not1, label %11, label %13, !prof !14

11:                                               ; preds = %entry, %8
  ret i1 false

12:                                               ; preds = %7
  tail call void @llvm.trap() #8
  unreachable

13:                                               ; preds = %8
  tail call void @llvm.trap() #8
  unreachable
}

; Function Attrs: nounwind
define weak_odr protected ptr @swift_dynamicCastClass(ptr %0, ptr %1) local_unnamed_addr #1 {
entry:
  %2 = load ptr, ptr %0, align 8, !tbaa !9
  %.not2 = icmp eq ptr %2, %1
  br i1 %.not2, label %._crit_edge, label %.lr.ph

.lr.ph:                                           ; preds = %entry, %6
  %3 = phi ptr [ %7, %6 ], [ %2, %entry ]
  %4 = load i64, ptr %3, align 8
  %5 = icmp eq i64 %4, 0
  br i1 %5, label %._crit_edge, label %6

6:                                                ; preds = %.lr.ph
  %7 = inttoptr i64 %4 to ptr
  %.not = icmp eq ptr %1, %7
  br i1 %.not, label %._crit_edge, label %.lr.ph

._crit_edge:                                      ; preds = %.lr.ph, %6, %entry
  %8 = phi ptr [ %0, %entry ], [ %0, %6 ], [ null, %.lr.ph ]
  ret ptr %8
}

; Function Attrs: nounwind
define weak_odr protected ptr @swift_dynamicCastClassUnconditional(ptr %0, ptr %1, ptr %2, i32 zeroext %3, i32 zeroext %4) local_unnamed_addr #1 {
entry:
  %5 = load ptr, ptr %0, align 8, !tbaa !9
  %.not2 = icmp eq ptr %5, %1
  br i1 %.not2, label %._crit_edge, label %.lr.ph

._crit_edge:                                      ; preds = %9, %entry
  ret ptr %0

.lr.ph:                                           ; preds = %entry, %9
  %6 = phi ptr [ %10, %9 ], [ %5, %entry ]
  %7 = load i64, ptr %6, align 8
  %8 = icmp eq i64 %7, 0
  br i1 %8, label %11, label %9

9:                                                ; preds = %.lr.ph
  %10 = inttoptr i64 %7 to ptr
  %.not = icmp eq ptr %1, %10
  br i1 %.not, label %._crit_edge, label %.lr.ph

11:                                               ; preds = %.lr.ph
  tail call void @llvm.trap() #8
  unreachable
}

; Function Attrs: nounwind
define weak_odr protected zeroext i1 @swift_dynamicCast(ptr %0, ptr %1, ptr %2, ptr %3, i64 %4) local_unnamed_addr #1 {
entry:
  %5 = and i64 %4, 2
  %6 = icmp ne i64 %5, 0
  %7 = tail call i8 @"$es7tryCast33_8BFEAB69C69C8B87ED137407D82370D4LL3dst0J8Metadata3src0lK013takeOnSuccesss07DynamicB6ResultABLLOSv_S3VSbtF"(ptr %0, ptr %3, ptr %1, ptr %2, i1 %6)
  switch i8 %7, label %8 [
    i8 0, label %10
    i8 1, label %9
    i8 2, label %16
  ]

8:                                                ; preds = %entry
  unreachable

9:                                                ; preds = %entry
  br i1 %6, label %.sink.split, label %16

10:                                               ; preds = %entry
  %11 = and i64 %4, 1
  %.not = icmp eq i64 %11, 0
  br i1 %.not, label %12, label %18, !prof !14

12:                                               ; preds = %10
  %13 = and i64 %4, 4
  %.not1 = icmp eq i64 %13, 0
  br i1 %.not1, label %16, label %.sink.split

.sink.split:                                      ; preds = %12, %9
  %.ph = phi i1 [ true, %9 ], [ false, %12 ]
  %arrayidx.i.i2 = getelementptr inbounds i8, ptr %2, i64 -8
  %14 = load ptr, ptr %arrayidx.i.i2, align 8, !tbaa !15
  %destroyFn.i3 = getelementptr inbounds nuw i8, ptr %14, i64 8
  %15 = load ptr, ptr %destroyFn.i3, align 8, !tbaa !17
  tail call void %15(ptr noundef %1, ptr noundef %2) #9
  br label %16

16:                                               ; preds = %.sink.split, %12, %9, %entry
  %17 = phi i1 [ true, %entry ], [ true, %9 ], [ false, %12 ], [ %.ph, %.sink.split ]
  ret i1 %17

18:                                               ; preds = %10
  tail call void @llvm.trap() #8
  unreachable
}

; Function Attrs: nounwind
define linkonce_odr hidden i8 @"$es7tryCast33_8BFEAB69C69C8B87ED137407D82370D4LL3dst0J8Metadata3src0lK013takeOnSuccesss07DynamicB6ResultABLLOSv_S3VSbtF"(ptr %0, ptr %1, ptr %2, ptr %3, i1 %4) local_unnamed_addr #1 {
entry:
  %5 = icmp eq ptr %3, %1
  br i1 %5, label %tailrecurse._crit_edge, label %.lr.ph

.lr.ph:                                           ; preds = %entry, %tailrecurse
  %.tr1323 = phi i1 [ %29, %tailrecurse ], [ %4, %entry ]
  %.tr1222 = phi ptr [ %26, %tailrecurse ], [ %3, %entry ]
  %.tr1121 = phi ptr [ %27, %tailrecurse ], [ %2, %entry ]
  %6 = tail call i8 @"$es12MetadataKindO8metadataABSgSV_tcfCTf4nd_n"(ptr %.tr1222)
  switch i8 %6, label %tailrecurse [
    i8 6, label %"$es12MetadataKindO21__derived_enum_equalsySbAB_ABtFZTf4nnd_n.exit"
    i8 3, label %7
    i8 4, label %"$es12MetadataKindO21__derived_enum_equalsySbAB_ABtFZTf4nnd_n.exit"
    i8 5, label %"$es12MetadataKindO21__derived_enum_equalsySbAB_ABtFZTf4nnd_n.exit"
  ]

7:                                                ; preds = %.lr.ph
  %8 = tail call i8 @"$es12MetadataKindO8metadataABSgSV_tcfCTf4nd_n"(ptr %1)
  %cond = icmp eq i8 %8, 3
  br i1 %cond, label %9, label %"$es12MetadataKindO21__derived_enum_equalsySbAB_ABtFZTf4nnd_n.exit"

9:                                                ; preds = %7
  %10 = load ptr, ptr %.tr1121, align 8
  %11 = load ptr, ptr %10, align 8, !tbaa !9
  %.not26 = icmp eq ptr %11, %1
  br i1 %.not26, label %._crit_edge, label %.lr.ph27

._crit_edge:                                      ; preds = %23, %9
  store ptr %10, ptr %0, align 8
  br i1 %.tr1323, label %"$es12MetadataKindO21__derived_enum_equalsySbAB_ABtFZTf4nnd_n.exit", label %12

12:                                               ; preds = %._crit_edge
  %or.cond.not = icmp sgt ptr %10, null
  br i1 %or.cond.not, label %13, label %"$es12MetadataKindO21__derived_enum_equalsySbAB_ABtFZTf4nnd_n.exit"

13:                                               ; preds = %12
  %14 = getelementptr inbounds nuw i8, ptr %10, i64 8
  %15 = load atomic i64, ptr %14 monotonic, align 8
  %16 = and i64 %15, 9223372036854775807
  %17 = icmp eq i64 %16, 9223372036854775807
  br i1 %17, label %"$es12MetadataKindO21__derived_enum_equalsySbAB_ABtFZTf4nnd_n.exit", label %18

18:                                               ; preds = %13
  %19 = atomicrmw add ptr %14, i64 1 monotonic, align 8
  br label %"$es12MetadataKindO21__derived_enum_equalsySbAB_ABtFZTf4nnd_n.exit"

.lr.ph27:                                         ; preds = %9, %23
  %20 = phi ptr [ %24, %23 ], [ %11, %9 ]
  %21 = load i64, ptr %20, align 8
  %22 = icmp eq i64 %21, 0
  br i1 %22, label %"$es12MetadataKindO21__derived_enum_equalsySbAB_ABtFZTf4nnd_n.exit", label %23

23:                                               ; preds = %.lr.ph27
  %24 = inttoptr i64 %21 to ptr
  %.not = icmp eq ptr %1, %24
  br i1 %.not, label %._crit_edge, label %.lr.ph27

tailrecurse:                                      ; preds = %.lr.ph
  %25 = tail call { ptr, ptr } @"$es29ExistentialTypeRepresentationO7projectySV8metadata_SV5valuetSVF"(ptr %.tr1121, i8 %6)
  %26 = extractvalue { ptr, ptr } %25, 0
  %27 = extractvalue { ptr, ptr } %25, 1
  %28 = icmp eq ptr %.tr1121, %27
  %29 = select i1 %.tr1323, i1 %28, i1 false
  %30 = icmp eq ptr %26, %1
  br i1 %30, label %tailrecurse._crit_edge, label %.lr.ph

tailrecurse._crit_edge:                           ; preds = %tailrecurse, %entry
  %.tr11.lcssa = phi ptr [ %2, %entry ], [ %27, %tailrecurse ]
  %.tr12.lcssa = phi ptr [ %3, %entry ], [ %26, %tailrecurse ]
  %.tr13.lcssa = phi i1 [ %4, %entry ], [ %29, %tailrecurse ]
  %arrayidx.i.i8 = getelementptr inbounds i8, ptr %.tr12.lcssa, i64 -8
  %31 = load ptr, ptr %arrayidx.i.i8, align 8, !tbaa !15
  br i1 %.tr13.lcssa, label %34, label %32

32:                                               ; preds = %tailrecurse._crit_edge
  %initializeWithCopyFn.i = getelementptr inbounds nuw i8, ptr %31, i64 16
  %33 = load ptr, ptr %initializeWithCopyFn.i, align 8, !tbaa !21
  %call1.i = tail call ptr %33(ptr noundef %0, ptr noundef %.tr11.lcssa, ptr noundef %.tr12.lcssa) #9
  br label %"$es12MetadataKindO21__derived_enum_equalsySbAB_ABtFZTf4nnd_n.exit"

34:                                               ; preds = %tailrecurse._crit_edge
  %initializeWithTakeFn.i = getelementptr inbounds nuw i8, ptr %31, i64 32
  %35 = load ptr, ptr %initializeWithTakeFn.i, align 8, !tbaa !22
  %call1.i9 = tail call ptr %35(ptr noundef %0, ptr noundef %.tr11.lcssa, ptr noundef %.tr12.lcssa) #9
  br label %"$es12MetadataKindO21__derived_enum_equalsySbAB_ABtFZTf4nnd_n.exit"

"$es12MetadataKindO21__derived_enum_equalsySbAB_ABtFZTf4nnd_n.exit": ; preds = %.lr.ph, %.lr.ph, %.lr.ph, %.lr.ph27, %7, %._crit_edge, %18, %13, %12, %34, %32
  %36 = phi i8 [ 1, %32 ], [ 2, %34 ], [ 1, %12 ], [ 1, %13 ], [ 1, %18 ], [ 2, %._crit_edge ], [ 0, %7 ], [ 0, %.lr.ph27 ], [ 0, %.lr.ph ], [ 0, %.lr.ph ], [ 0, %.lr.ph ]
  ret i8 %36
}

; Function Attrs: nounwind
define linkonce_odr hidden { ptr, ptr } @"$es29ExistentialTypeRepresentationO7projectySV8metadata_SV5valuetSVF"(ptr %0, i8 %1) local_unnamed_addr #1 {
entry:
  switch i8 %1, label %2 [
    i8 0, label %16
    i8 1, label %13
    i8 2, label %3
  ]

2:                                                ; preds = %entry
  unreachable

3:                                                ; preds = %entry
  %4 = load ptr, ptr %0, align 8
  %5 = getelementptr inbounds nuw i8, ptr %4, i64 16
  %6 = load ptr, ptr %5, align 8
  %arrayidx.i.i = getelementptr inbounds i8, ptr %6, i64 -8
  %7 = load ptr, ptr %arrayidx.i.i, align 8, !tbaa !15
  %flags1.i.i = getelementptr inbounds nuw i8, ptr %7, i64 80
  %8 = load i32, ptr %flags1.i.i, align 8, !tbaa !23
  %and.i.i = and i32 %8, 255
  %conv.i.i = zext nneg i32 %and.i.i to i64
  %9 = add nuw nsw i64 %conv.i.i, 32
  %10 = xor i64 %conv.i.i, -1
  %11 = and i64 %9, %10
  %12 = getelementptr inbounds nuw i8, ptr %4, i64 %11
  br label %28

13:                                               ; preds = %entry
  %14 = load ptr, ptr %0, align 8
  %15 = load ptr, ptr %14, align 8
  br label %28

16:                                               ; preds = %entry
  %17 = getelementptr inbounds nuw i8, ptr %0, i64 24
  %18 = load ptr, ptr %17, align 8
  %arrayidx.i.i7 = getelementptr inbounds i8, ptr %18, i64 -8
  %19 = load ptr, ptr %arrayidx.i.i7, align 8, !tbaa !15
  %flags.i = getelementptr inbounds nuw i8, ptr %19, i64 80
  %20 = load i32, ptr %flags.i, align 8, !tbaa !23
  %21 = and i32 %20, 131072
  %.not = icmp eq i32 %21, 0
  br i1 %.not, label %28, label %22

22:                                               ; preds = %16
  %23 = load ptr, ptr %0, align 8
  %and.i.i10 = and i32 %20, 255
  %conv.i.i11 = zext nneg i32 %and.i.i10 to i64
  %24 = add nuw nsw i64 %conv.i.i11, 16
  %25 = xor i64 %conv.i.i11, -1
  %26 = and i64 %24, %25
  %27 = getelementptr inbounds nuw i8, ptr %23, i64 %26
  br label %28

28:                                               ; preds = %16, %22, %13, %3
  %29 = phi ptr [ %6, %3 ], [ %15, %13 ], [ %18, %22 ], [ %18, %16 ]
  %30 = phi ptr [ %12, %3 ], [ %14, %13 ], [ %27, %22 ], [ %0, %16 ]
  %31 = insertvalue { ptr, ptr } undef, ptr %29, 0
  %32 = insertvalue { ptr, ptr } %31, ptr %30, 1
  ret { ptr, ptr } %32
}

; Function Attrs: nounwind
define weak_odr protected void @swift_once(ptr %0, ptr %1, ptr %2) local_unnamed_addr #1 {
entry:
  %3 = load atomic i64, ptr %0 acquire, align 8
  %4 = icmp slt i64 %3, 0
  br i1 %4, label %.loopexit, label %5

5:                                                ; preds = %entry
  %6 = cmpxchg ptr %0, i64 0, i64 1 monotonic monotonic, align 8
  %7 = extractvalue { i64, i1 } %6, 1
  br i1 %7, label %10, label %.preheader

.preheader:                                       ; preds = %5, %.preheader
  %8 = load atomic i64, ptr %0 acquire, align 8
  %9 = icmp sgt i64 %8, -1
  br i1 %9, label %.preheader, label %.loopexit

10:                                               ; preds = %5
  tail call void %1(ptr %2) #10
  store atomic i64 -1, ptr %0 release, align 8
  br label %.loopexit

.loopexit:                                        ; preds = %.preheader, %entry, %10
  ret void
}

; Function Attrs: nounwind
define weak_odr protected void @swift_deletedMethodError() local_unnamed_addr #1 {
entry:
  tail call void @llvm.trap() #8
  unreachable
}

; Function Attrs: nounwind
define weak_odr protected void @swift_getErrorValue(ptr %0, ptr %1, ptr %2) local_unnamed_addr #1 {
entry:
  %3 = getelementptr inbounds nuw i8, ptr %0, i64 16
  %4 = load ptr, ptr %3, align 8
  %5 = getelementptr inbounds nuw i8, ptr %0, i64 24
  %6 = load ptr, ptr %5, align 8
  %arrayidx.i.i = getelementptr inbounds i8, ptr %4, i64 -8
  %7 = load ptr, ptr %arrayidx.i.i, align 8, !tbaa !15
  %flags1.i.i = getelementptr inbounds nuw i8, ptr %7, i64 80
  %8 = load i32, ptr %flags1.i.i, align 8, !tbaa !23
  %and.i.i = and i32 %8, 255
  %conv.i.i = zext nneg i32 %and.i.i to i64
  %9 = add nuw nsw i64 %conv.i.i, 32
  %10 = xor i64 %conv.i.i, -1
  %11 = and i64 %9, %10
  %12 = getelementptr inbounds nuw i8, ptr %0, i64 %11
  store ptr %12, ptr %2, align 8
  %.elt2 = getelementptr inbounds nuw i8, ptr %2, i64 8
  store ptr %4, ptr %.elt2, align 8
  %.elt3 = getelementptr inbounds nuw i8, ptr %2, i64 16
  store ptr %6, ptr %.elt3, align 8
  ret void
}

; Function Attrs: nounwind
define weak_odr protected signext i32 @_swift_exceptionPersonality(i32 signext %0, i32 signext %1, i64 %2, ptr %3, ptr %4) #1 {
entry:
  tail call void @llvm.trap() #8
  unreachable
}

; Function Attrs: noinline nounwind
define weak_odr protected void @swift_clearSensitive(ptr %0, i64 %1) local_unnamed_addr #4 {
entry:
  %2 = icmp slt i64 %1, 0
  br i1 %2, label %5, label %3, !prof !24

3:                                                ; preds = %entry
  %4 = icmp eq i64 %1, 0
  br i1 %4, label %.loopexit, label %.preheader.preheader

.preheader.preheader:                             ; preds = %3
  tail call void @llvm.memset.p0.i64(ptr align 1 %0, i8 0, i64 %1, i1 false)
  br label %.loopexit

.loopexit:                                        ; preds = %.preheader.preheader, %3
  ret void

5:                                                ; preds = %entry
  tail call void @llvm.trap() #8
  unreachable
}

; Function Attrs: nounwind
define weak_odr protected i64 @swift_retainCount(ptr %0) local_unnamed_addr #1 {
entry:
  %or.cond.not = icmp sgt ptr %0, null
  br i1 %or.cond.not, label %1, label %5

1:                                                ; preds = %entry
  %2 = getelementptr inbounds nuw i8, ptr %0, i64 8
  %3 = load atomic i64, ptr %2 acquire, align 8
  %4 = and i64 %3, 9223372036854775807
  br label %5

5:                                                ; preds = %entry, %1
  %6 = phi i64 [ %4, %1 ], [ 0, %entry ]
  ret i64 %6
}

; Function Attrs: nounwind
define linkonce_odr hidden i8 @"$es12MetadataKindO8metadataABSgSV_tcfCTf4nd_n"(ptr %0) local_unnamed_addr #1 {
entry:
  %1 = load i64, ptr %0, align 8
  switch i64 %1, label %2 [
    i64 0, label %11
    i64 512, label %10
    i64 513, label %switch.lookup
    i64 771, label %4
  ]

2:                                                ; preds = %entry
  %3 = icmp ugt i64 %1, 2047
  br i1 %3, label %switch.lookup, label %9

4:                                                ; preds = %entry
  %5 = getelementptr inbounds nuw i8, ptr %0, i64 8
  %6 = load i64, ptr %5, align 8
  %7 = trunc nuw i64 %6 to i8
  %8 = icmp ult i64 %6, 3
  br i1 %8, label %switch.lookup, label %9

9:                                                ; preds = %4, %2
  br label %switch.lookup

10:                                               ; preds = %entry
  br label %switch.lookup

11:                                               ; preds = %entry
  br label %switch.lookup

switch.lookup:                                    ; preds = %4, %entry, %2, %11, %10, %9
  %12 = phi i8 [ 6, %9 ], [ 4, %10 ], [ 3, %11 ], [ 3, %2 ], [ 5, %entry ], [ %7, %4 ]
  ret i8 %12
}

; Function Attrs: nocallback nofree nosync nounwind speculatable willreturn memory(none)
declare i64 @llvm.umin.i64(i64, i64) #5

; Function Attrs: nocallback nofree nounwind willreturn memory(argmem: write)
declare void @llvm.memset.p0.i64(ptr writeonly captures(none), i8, i64, i1 immarg) #6

; Function Attrs: nounwind
define weak_odr protected ptr @swift_retain(ptr %0) local_unnamed_addr #1 {
  %2 = tail call ptr @0(ptr %0) #1
  ret ptr %2
}

; Function Attrs: nounwind
define weak_odr protected ptr @swift_errorRetain(ptr %0) local_unnamed_addr #1 {
  %2 = tail call ptr @0(ptr %0) #1
  ret ptr %2
}

attributes #0 = { mustprogress nofree norecurse nosync nounwind willreturn memory(argmem: read) "no-trapping-math"="true" "stack-protector-buffer-size"="8" "target-cpu"="generic-rv64" "target-features"="+64bit,+a,+c,+m,+relax,+zaamo,+zalrsc,+zca,+zmmul,-b,-d,-e,-experimental-p,-experimental-smctr,-experimental-ssctr,-experimental-svukte,-experimental-xqccmp,-experimental-xqcia,-experimental-xqciac,-experimental-xqcibi,-experimental-xqcibm,-experimental-xqcicli,-experimental-xqcicm,-experimental-xqcics,-experimental-xqcicsr,-experimental-xqciint,-experimental-xqciio,-experimental-xqcilb,-experimental-xqcili,-experimental-xqcilia,-experimental-xqcilo,-experimental-xqcilsm,-experimental-xqcisim,-experimental-xqcisls,-experimental-xqcisync,-experimental-xrivosvisni,-experimental-xrivosvizip,-experimental-xsfmclic,-experimental-xsfsclic,-experimental-zalasr,+experimental-zicfilp,+experimental-zicfiss,-experimental-zvbc32e,-experimental-zvkgs,-experimental-zvqdotq,-f,-h,-q,-sdext,-sdtrig,-sha,-shcounterenw,-shgatpa,-shlcofideleg,-shtvala,-shvsatpa,-shvstvala,-shvstvecd,-smaia,-smcdeleg,-smcntrpmf,-smcsrind,-smdbltrp,-smepmp,-smmpm,-smnpm,-smrnmi,-smstateen,-ssaia,-ssccfg,-ssccptr,-sscofpmf,-sscounterenw,-sscsrind,-ssdbltrp,-ssnpm,-sspm,-ssqosid,-ssstateen,-ssstrict,-sstc,-sstvala,-sstvecd,-ssu64xl,-supm,-svade,-svadu,-svbare,-svinval,-svnapot,-svpbmt,-svvptc,-v,-xandesbfhcvt,-xandesperf,-xandesvbfhcvt,-xandesvdot,-xandesvpackfph,-xandesvsintload,-xcvalu,-xcvbi,-xcvbitmanip,-xcvelw,-xcvmac,-xcvmem,-xcvsimd,-xmipscbop,-xmipscmov,-xmipslsp,-xsfcease,-xsfmm128t,-xsfmm16t,-xsfmm32a16f,-xsfmm32a32f,-xsfmm32a8f,-xsfmm32a8i,-xsfmm32t,-xsfmm64a64f,-xsfmm64t,-xsfmmbase,-xsfvcp,-xsfvfnrclipxfqf,-xsfvfwmaccqqq,-xsfvqmaccdod,-xsfvqmaccqoq,-xsifivecdiscarddlone,-xsifivecflushdlone,-xtheadba,-xtheadbb,-xtheadbs,-xtheadcmo,-xtheadcondmov,-xtheadfmemidx,-xtheadmac,-xtheadmemidx,-xtheadmempair,-xtheadsync,-xtheadvdot,-xventanacondops,-xwchc,-za128rs,-za64rs,-zabha,-zacas,-zama16b,-zawrs,-zba,-zbb,-zbc,-zbkb,-zbkc,-zbkx,-zbs,-zcb,-zcd,-zce,-zcf,-zclsd,-zcmop,-zcmp,-zcmt,-zdinx,-zfa,-zfbfmin,-zfh,-zfhmin,-zfinx,-zhinx,-zhinxmin,-zic64b,-zicbom,-zicbop,-zicboz,-ziccamoa,-ziccamoc,-ziccif,-zicclsm,-ziccrse,-zicntr,-zicond,+zicsr,-zifencei,-zihintntl,-zihintpause,-zihpm,-zilsd,+zimop,-zk,-zkn,-zknd,-zkne,-zknh,-zkr,-zks,-zksed,-zksh,-zkt,-ztso,-zvbb,-zvbc,-zve32f,-zve32x,-zve64d,-zve64f,-zve64x,-zvfbfmin,-zvfbfwma,-zvfh,-zvfhmin,-zvkb,-zvkg,-zvkn,-zvknc,-zvkned,-zvkng,-zvknha,-zvknhb,-zvks,-zvksc,-zvksed,-zvksg,-zvksh,-zvkt,-zvl1024b,-zvl128b,-zvl16384b,-zvl2048b,-zvl256b,-zvl32768b,-zvl32b,-zvl4096b,-zvl512b,-zvl64b,-zvl65536b,-zvl8192b" }
attributes #1 = { nounwind "no-trapping-math"="true" "stack-protector-buffer-size"="8" "target-cpu"="generic-rv64" "target-features"="+64bit,+a,+c,+m,+relax,+zaamo,+zalrsc,+zca,+zmmul,-b,-d,-e,-experimental-p,-experimental-smctr,-experimental-ssctr,-experimental-svukte,-experimental-xqccmp,-experimental-xqcia,-experimental-xqciac,-experimental-xqcibi,-experimental-xqcibm,-experimental-xqcicli,-experimental-xqcicm,-experimental-xqcics,-experimental-xqcicsr,-experimental-xqciint,-experimental-xqciio,-experimental-xqcilb,-experimental-xqcili,-experimental-xqcilia,-experimental-xqcilo,-experimental-xqcilsm,-experimental-xqcisim,-experimental-xqcisls,-experimental-xqcisync,-experimental-xrivosvisni,-experimental-xrivosvizip,-experimental-xsfmclic,-experimental-xsfsclic,-experimental-zalasr,+experimental-zicfilp,+experimental-zicfiss,-experimental-zvbc32e,-experimental-zvkgs,-experimental-zvqdotq,-f,-h,-q,-sdext,-sdtrig,-sha,-shcounterenw,-shgatpa,-shlcofideleg,-shtvala,-shvsatpa,-shvstvala,-shvstvecd,-smaia,-smcdeleg,-smcntrpmf,-smcsrind,-smdbltrp,-smepmp,-smmpm,-smnpm,-smrnmi,-smstateen,-ssaia,-ssccfg,-ssccptr,-sscofpmf,-sscounterenw,-sscsrind,-ssdbltrp,-ssnpm,-sspm,-ssqosid,-ssstateen,-ssstrict,-sstc,-sstvala,-sstvecd,-ssu64xl,-supm,-svade,-svadu,-svbare,-svinval,-svnapot,-svpbmt,-svvptc,-v,-xandesbfhcvt,-xandesperf,-xandesvbfhcvt,-xandesvdot,-xandesvpackfph,-xandesvsintload,-xcvalu,-xcvbi,-xcvbitmanip,-xcvelw,-xcvmac,-xcvmem,-xcvsimd,-xmipscbop,-xmipscmov,-xmipslsp,-xsfcease,-xsfmm128t,-xsfmm16t,-xsfmm32a16f,-xsfmm32a32f,-xsfmm32a8f,-xsfmm32a8i,-xsfmm32t,-xsfmm64a64f,-xsfmm64t,-xsfmmbase,-xsfvcp,-xsfvfnrclipxfqf,-xsfvfwmaccqqq,-xsfvqmaccdod,-xsfvqmaccqoq,-xsifivecdiscarddlone,-xsifivecflushdlone,-xtheadba,-xtheadbb,-xtheadbs,-xtheadcmo,-xtheadcondmov,-xtheadfmemidx,-xtheadmac,-xtheadmemidx,-xtheadmempair,-xtheadsync,-xtheadvdot,-xventanacondops,-xwchc,-za128rs,-za64rs,-zabha,-zacas,-zama16b,-zawrs,-zba,-zbb,-zbc,-zbkb,-zbkc,-zbkx,-zbs,-zcb,-zcd,-zce,-zcf,-zclsd,-zcmop,-zcmp,-zcmt,-zdinx,-zfa,-zfbfmin,-zfh,-zfhmin,-zfinx,-zhinx,-zhinxmin,-zic64b,-zicbom,-zicbop,-zicboz,-ziccamoa,-ziccamoc,-ziccif,-zicclsm,-ziccrse,-zicntr,-zicond,+zicsr,-zifencei,-zihintntl,-zihintpause,-zihpm,-zilsd,+zimop,-zk,-zkn,-zknd,-zkne,-zknh,-zkr,-zks,-zksed,-zksh,-zkt,-ztso,-zvbb,-zvbc,-zve32f,-zve32x,-zve64d,-zve64f,-zve64x,-zvfbfmin,-zvfbfwma,-zvfh,-zvfhmin,-zvkb,-zvkg,-zvkn,-zvknc,-zvkned,-zvkng,-zvknha,-zvknhb,-zvks,-zvksc,-zvksed,-zvksg,-zvksh,-zvkt,-zvl1024b,-zvl128b,-zvl16384b,-zvl2048b,-zvl256b,-zvl32768b,-zvl32b,-zvl4096b,-zvl512b,-zvl64b,-zvl65536b,-zvl8192b" }
attributes #2 = { mustprogress nofree norecurse nosync nounwind willreturn memory(none) "no-trapping-math"="true" "stack-protector-buffer-size"="8" "target-cpu"="generic-rv64" "target-features"="+64bit,+a,+c,+m,+relax,+zaamo,+zalrsc,+zca,+zmmul,-b,-d,-e,-experimental-p,-experimental-smctr,-experimental-ssctr,-experimental-svukte,-experimental-xqccmp,-experimental-xqcia,-experimental-xqciac,-experimental-xqcibi,-experimental-xqcibm,-experimental-xqcicli,-experimental-xqcicm,-experimental-xqcics,-experimental-xqcicsr,-experimental-xqciint,-experimental-xqciio,-experimental-xqcilb,-experimental-xqcili,-experimental-xqcilia,-experimental-xqcilo,-experimental-xqcilsm,-experimental-xqcisim,-experimental-xqcisls,-experimental-xqcisync,-experimental-xrivosvisni,-experimental-xrivosvizip,-experimental-xsfmclic,-experimental-xsfsclic,-experimental-zalasr,+experimental-zicfilp,+experimental-zicfiss,-experimental-zvbc32e,-experimental-zvkgs,-experimental-zvqdotq,-f,-h,-q,-sdext,-sdtrig,-sha,-shcounterenw,-shgatpa,-shlcofideleg,-shtvala,-shvsatpa,-shvstvala,-shvstvecd,-smaia,-smcdeleg,-smcntrpmf,-smcsrind,-smdbltrp,-smepmp,-smmpm,-smnpm,-smrnmi,-smstateen,-ssaia,-ssccfg,-ssccptr,-sscofpmf,-sscounterenw,-sscsrind,-ssdbltrp,-ssnpm,-sspm,-ssqosid,-ssstateen,-ssstrict,-sstc,-sstvala,-sstvecd,-ssu64xl,-supm,-svade,-svadu,-svbare,-svinval,-svnapot,-svpbmt,-svvptc,-v,-xandesbfhcvt,-xandesperf,-xandesvbfhcvt,-xandesvdot,-xandesvpackfph,-xandesvsintload,-xcvalu,-xcvbi,-xcvbitmanip,-xcvelw,-xcvmac,-xcvmem,-xcvsimd,-xmipscbop,-xmipscmov,-xmipslsp,-xsfcease,-xsfmm128t,-xsfmm16t,-xsfmm32a16f,-xsfmm32a32f,-xsfmm32a8f,-xsfmm32a8i,-xsfmm32t,-xsfmm64a64f,-xsfmm64t,-xsfmmbase,-xsfvcp,-xsfvfnrclipxfqf,-xsfvfwmaccqqq,-xsfvqmaccdod,-xsfvqmaccqoq,-xsifivecdiscarddlone,-xsifivecflushdlone,-xtheadba,-xtheadbb,-xtheadbs,-xtheadcmo,-xtheadcondmov,-xtheadfmemidx,-xtheadmac,-xtheadmemidx,-xtheadmempair,-xtheadsync,-xtheadvdot,-xventanacondops,-xwchc,-za128rs,-za64rs,-zabha,-zacas,-zama16b,-zawrs,-zba,-zbb,-zbc,-zbkb,-zbkc,-zbkx,-zbs,-zcb,-zcd,-zce,-zcf,-zclsd,-zcmop,-zcmp,-zcmt,-zdinx,-zfa,-zfbfmin,-zfh,-zfhmin,-zfinx,-zhinx,-zhinxmin,-zic64b,-zicbom,-zicbop,-zicboz,-ziccamoa,-ziccamoc,-ziccif,-zicclsm,-ziccrse,-zicntr,-zicond,+zicsr,-zifencei,-zihintntl,-zihintpause,-zihpm,-zilsd,+zimop,-zk,-zkn,-zknd,-zkne,-zknh,-zkr,-zks,-zksed,-zksh,-zkt,-ztso,-zvbb,-zvbc,-zve32f,-zve32x,-zve64d,-zve64f,-zve64x,-zvfbfmin,-zvfbfwma,-zvfh,-zvfhmin,-zvkb,-zvkg,-zvkn,-zvknc,-zvkned,-zvkng,-zvknha,-zvknhb,-zvks,-zvksc,-zvksed,-zvksg,-zvksh,-zvkt,-zvl1024b,-zvl128b,-zvl16384b,-zvl2048b,-zvl256b,-zvl32768b,-zvl32b,-zvl4096b,-zvl512b,-zvl64b,-zvl65536b,-zvl8192b" }
attributes #3 = { cold noreturn nounwind memory(inaccessiblemem: write) }
attributes #4 = { noinline nounwind "no-trapping-math"="true" "stack-protector-buffer-size"="8" "target-cpu"="generic-rv64" "target-features"="+64bit,+a,+c,+m,+relax,+zaamo,+zalrsc,+zca,+zmmul,-b,-d,-e,-experimental-p,-experimental-smctr,-experimental-ssctr,-experimental-svukte,-experimental-xqccmp,-experimental-xqcia,-experimental-xqciac,-experimental-xqcibi,-experimental-xqcibm,-experimental-xqcicli,-experimental-xqcicm,-experimental-xqcics,-experimental-xqcicsr,-experimental-xqciint,-experimental-xqciio,-experimental-xqcilb,-experimental-xqcili,-experimental-xqcilia,-experimental-xqcilo,-experimental-xqcilsm,-experimental-xqcisim,-experimental-xqcisls,-experimental-xqcisync,-experimental-xrivosvisni,-experimental-xrivosvizip,-experimental-xsfmclic,-experimental-xsfsclic,-experimental-zalasr,+experimental-zicfilp,+experimental-zicfiss,-experimental-zvbc32e,-experimental-zvkgs,-experimental-zvqdotq,-f,-h,-q,-sdext,-sdtrig,-sha,-shcounterenw,-shgatpa,-shlcofideleg,-shtvala,-shvsatpa,-shvstvala,-shvstvecd,-smaia,-smcdeleg,-smcntrpmf,-smcsrind,-smdbltrp,-smepmp,-smmpm,-smnpm,-smrnmi,-smstateen,-ssaia,-ssccfg,-ssccptr,-sscofpmf,-sscounterenw,-sscsrind,-ssdbltrp,-ssnpm,-sspm,-ssqosid,-ssstateen,-ssstrict,-sstc,-sstvala,-sstvecd,-ssu64xl,-supm,-svade,-svadu,-svbare,-svinval,-svnapot,-svpbmt,-svvptc,-v,-xandesbfhcvt,-xandesperf,-xandesvbfhcvt,-xandesvdot,-xandesvpackfph,-xandesvsintload,-xcvalu,-xcvbi,-xcvbitmanip,-xcvelw,-xcvmac,-xcvmem,-xcvsimd,-xmipscbop,-xmipscmov,-xmipslsp,-xsfcease,-xsfmm128t,-xsfmm16t,-xsfmm32a16f,-xsfmm32a32f,-xsfmm32a8f,-xsfmm32a8i,-xsfmm32t,-xsfmm64a64f,-xsfmm64t,-xsfmmbase,-xsfvcp,-xsfvfnrclipxfqf,-xsfvfwmaccqqq,-xsfvqmaccdod,-xsfvqmaccqoq,-xsifivecdiscarddlone,-xsifivecflushdlone,-xtheadba,-xtheadbb,-xtheadbs,-xtheadcmo,-xtheadcondmov,-xtheadfmemidx,-xtheadmac,-xtheadmemidx,-xtheadmempair,-xtheadsync,-xtheadvdot,-xventanacondops,-xwchc,-za128rs,-za64rs,-zabha,-zacas,-zama16b,-zawrs,-zba,-zbb,-zbc,-zbkb,-zbkc,-zbkx,-zbs,-zcb,-zcd,-zce,-zcf,-zclsd,-zcmop,-zcmp,-zcmt,-zdinx,-zfa,-zfbfmin,-zfh,-zfhmin,-zfinx,-zhinx,-zhinxmin,-zic64b,-zicbom,-zicbop,-zicboz,-ziccamoa,-ziccamoc,-ziccif,-zicclsm,-ziccrse,-zicntr,-zicond,+zicsr,-zifencei,-zihintntl,-zihintpause,-zihpm,-zilsd,+zimop,-zk,-zkn,-zknd,-zkne,-zknh,-zkr,-zks,-zksed,-zksh,-zkt,-ztso,-zvbb,-zvbc,-zve32f,-zve32x,-zve64d,-zve64f,-zve64x,-zvfbfmin,-zvfbfwma,-zvfh,-zvfhmin,-zvkb,-zvkg,-zvkn,-zvknc,-zvkned,-zvkng,-zvknha,-zvknhb,-zvks,-zvksc,-zvksed,-zvksg,-zvksh,-zvkt,-zvl1024b,-zvl128b,-zvl16384b,-zvl2048b,-zvl256b,-zvl32768b,-zvl32b,-zvl4096b,-zvl512b,-zvl64b,-zvl65536b,-zvl8192b" }
attributes #5 = { nocallback nofree nosync nounwind speculatable willreturn memory(none) }
attributes #6 = { nocallback nofree nounwind willreturn memory(argmem: write) }
attributes #7 = { noinline }
attributes #8 = { nomerge }
attributes #9 = { nounwind optsize }
attributes #10 = { nounwind }

!swift.module.flags = !{!0}
!llvm.module.flags = !{!1, !2, !3, !5, !6, !7, !8, !25, !26, !27}
!llvm.linker.options = !{}

!0 = !{!"standard-library", i1 false}
!1 = !{i32 1, !"wchar_size", i32 4}
!2 = !{i32 1, !"target-abi", !"lp64"}
!3 = !{i32 6, !"riscv-isa", !4}
!4 = !{!"rv64i2p1_m2p0_a2p1_c2p0_zmmul1p0_zaamo1p0_zalrsc1p0_zca1p0_zicfilp1p0_zicfiss1p0_zicsr2p0_zimop1p0"}
!5 = !{i32 8, !"PIC Level", i32 2}
!6 = !{i32 8, !"SmallDataLimit", i32 0}
!7 = !{i32 4, !"Objective-C Garbage Collection", i32 100927232}
!8 = !{i32 1, !"Swift Version", i32 7}
!9 = !{!10, !11, i64 0}
!10 = !{!"EmbeddedHeapObject", !11, i64 0}
!11 = !{!"any pointer", !12, i64 0}
!12 = !{!"omnipotent char", !13, i64 0}
!13 = !{!"Simple C/C++ TBAA"}
!14 = !{!"branch_weights", !"expected", i32 2000, i32 1}
!15 = !{!16, !11, i64 0}
!16 = !{!"", !11, i64 0}
!17 = !{!18, !11, i64 8}
!18 = !{!"", !11, i64 0, !11, i64 8, !11, i64 16, !11, i64 24, !11, i64 32, !11, i64 40, !11, i64 48, !11, i64 56, !19, i64 64, !19, i64 72, !20, i64 80}
!19 = !{!"long", !12, i64 0}
!20 = !{!"int", !12, i64 0}
!21 = !{!18, !11, i64 16}
!22 = !{!18, !11, i64 32}
!23 = !{!18, !20, i64 80}
!24 = !{!"branch_weights", !"expected", i32 1, i32 2000}
!25 = !{i32 8, !"cf-protection-branch", i32 1}
!26 = !{i32 8, !"cf-protection-return", i32 1}
!27 = !{i32 1, !"cf-branch-label-scheme", !"unlabeled"}
