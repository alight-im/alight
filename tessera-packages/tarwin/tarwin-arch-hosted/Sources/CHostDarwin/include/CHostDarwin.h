#ifndef C_HOST_DARWIN_H
#define C_HOST_DARWIN_H
#include <stdint.h>
#include <mach/mach.h>
#include <mach/notify.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <spawn.h>
#include <sys/event.h>

typedef struct {
  int32_t kind;
  mach_port_t thread_port;
  kern_return_t handling_error;
  uint64_t thread_id;
  uint64_t code, subcode, fault_address, pc, sp, x[29];
} th_exception;
typedef int (*th_exception_callback)(void *, th_exception *);
typedef void (*th_exception_will_terminate_callback)(void *, const th_exception *);
typedef void (*th_exception_termination_callback)(void *, const th_exception *, kern_return_t);
typedef int64_t *hosted_exception_data_t;

typedef struct {
  mach_port_t target;
  int task;
  int active;
  mach_msg_type_number_t count;
  exception_mask_t masks[EXC_TYPES_COUNT];
  exception_handler_t ports[EXC_TYPES_COUNT];
  exception_behavior_t behaviors[EXC_TYPES_COUNT];
  thread_state_flavor_t flavors[EXC_TYPES_COUNT];
} th_exception_port_state;

int th_exception_receive(mach_port_t, mach_port_t, mach_msg_timeout_t,
    th_exception_callback, th_exception_will_terminate_callback,
    th_exception_termination_callback, void *);
int th_exception_stop_code(void);
int th_exception_timeout_code(void);
int th_exception_install(mach_port_t, mach_port_t, int);
int th_exception_install_mask(mach_port_t, mach_port_t, int, exception_mask_t);
int th_exception_install_save(mach_port_t, mach_port_t, int, th_exception_port_state *);
int th_exception_restore_saved(th_exception_port_state *);
int th_exception_copy_handler(mach_port_t, exception_mask_t, int, mach_port_t *);
/// The user-ABI form of one out-of-line memory descriptor. Its byte fields
/// are widened here so Swift never depends on imported C bitfield layout.
typedef struct {
  uint64_t address;
  uint64_t size;
  uint8_t deallocate;
  uint8_t copy;
  uint8_t type;
} th_mach_ool_descriptor;

/// The user-ABI form of one guarded port descriptor, widened so Swift never
/// depends on imported C bitfield layout.
typedef struct {
  uint64_t context;
  uint32_t name;
  uint16_t flags;
  uint8_t disposition;
  uint8_t type;
} th_mach_guarded_port_descriptor;

size_t th_mach_port_descriptor_bytes(void);
size_t th_mach_ool_descriptor_bytes(void);
size_t th_mach_guarded_port_descriptor_bytes(void);
uint8_t th_mach_descriptor_type(const void *);
int th_mach_receive_guarded_option(void);
kern_return_t th_mach_port_construct_receive(mach_port_t *, mach_port_context_t,
    uint32_t, mach_port_msgcount_t);
kern_return_t th_mach_port_set_queue_limit(mach_port_t, mach_port_msgcount_t);
kern_return_t th_mach_port_queue_limit(mach_port_t, mach_port_msgcount_t *);

/// The public subject identity extracted through the audit-system routines.
/// The token itself remains opaque; the process number and version together
/// identify one execution even after a process number is recycled.
typedef struct {
  uint32_t audit_user_id;
  uint32_t effective_user_id;
  uint32_t effective_group_id;
  uint32_t real_user_id;
  uint32_t real_group_id;
  int32_t process_id;
  int32_t process_version;
  int32_t audit_session_id;
} th_audit_identity;

void th_mach_audit_identity(const audit_token_t *, th_audit_identity *);
kern_return_t th_task_audit_identity(mach_port_t, th_audit_identity *);
void th_mach_write_ool_descriptor(void *, const th_mach_ool_descriptor *);
void th_mach_read_ool_descriptor(const void *, th_mach_ool_descriptor *);
void th_mach_write_guarded_port_descriptor(void *, const th_mach_guarded_port_descriptor *);
void th_mach_read_guarded_port_descriptor(const void *, th_mach_guarded_port_descriptor *);

typedef void *th_workgroup_join_token_t;
void *th_workgroup_interval_create(const char *, int *);
void th_workgroup_interval_destroy(void *);
int th_workgroup_interval_join(void *, th_workgroup_join_token_t *);
void th_workgroup_interval_leave(void *, th_workgroup_join_token_t);
int th_workgroup_interval_is_member(void *);
int th_workgroup_interval_start(void *, uint64_t, uint64_t);
int th_workgroup_interval_update(void *, uint64_t);
int th_workgroup_interval_finish(void *);
void th_workgroup_interval_cancel(void *);
int th_workgroup_interval_testcancel(void *);

typedef struct { pthread_override_t override; int realtime; } th_scheduling_state;
int th_initialize_worker(void);
int th_apply_policy(pthread_t, th_scheduling_state *, int, uint64_t, uint64_t, uint64_t);
int th_read_time_constraint(pthread_t, uint64_t *, uint64_t *, uint64_t *);
void th_release_policy(th_scheduling_state *);
void th_deliberate_fault(void);
int th_posix_spawnattr_set_task_launch(posix_spawnattr_t *, int);
int th_signal_state_is_clean(void);
int th_kevent(int, const struct kevent *, int, struct kevent *, int, const struct timespec *);
#endif
