#include "CHostDarwin.h"
#include "hosted_excServer.h"
#include <mach/arm/thread_status.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <bsm/libbsm.h>
#include <errno.h>
#include <signal.h>
#include <string.h>
#include <stdlib.h>
#include <os/clock.h>
#include <os/object.h>
#include <os/workgroup.h>

static _Thread_local th_exception_callback callback;
static _Thread_local th_exception_will_terminate_callback will_terminate_callback;
static _Thread_local th_exception_termination_callback termination_callback;
static _Thread_local void *callback_context;

static int th_terminate_task(mach_port_t task) {
  pid_t pid = -1;
  kern_return_t result = pid_for_task(task, &pid);
  if (result != KERN_SUCCESS) return result;
  if (pid <= 0) return KERN_FAILURE;
  return kill(pid, SIGKILL) == 0 ? KERN_SUCCESS : errno;
}

/// A hosted task must not inherit the spawning worker's signal state: an
/// inherited mask could keep even SIGCONT from resuming the suspended launch,
/// and an ignored disposition survives exec. Every resettable signal returns
/// to its default while SIGKILL and SIGSTOP already retain theirs.
int th_posix_spawnattr_set_task_launch(posix_spawnattr_t *attributes,
    int start_suspended) {
  sigset_t empty;
  sigset_t defaults;
  sigemptyset(&empty);
  sigemptyset(&defaults);
  for (int signal = 1; signal < NSIG; signal++) {
    if (signal == SIGKILL || signal == SIGSTOP) continue;
    if (sigaddset(&defaults, signal) != 0) return errno;
  }
  int status = posix_spawnattr_setsigmask(attributes, &empty);
  if (status != 0) return status;
  status = posix_spawnattr_setsigdefault(attributes, &defaults);
  if (status != 0) return status;
  short flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK |
    POSIX_SPAWN_SETSIGDEF;
  if (start_suspended) flags |= POSIX_SPAWN_START_SUSPENDED;
  return posix_spawnattr_setflags(attributes, flags);
}

int th_signal_state_is_clean(void) {
  sigset_t mask;
  sigemptyset(&mask);
  if (sigprocmask(SIG_BLOCK, NULL, &mask) != 0) return 0;
  for (int signal = 1; signal < NSIG; signal++) {
    if (sigismember(&mask, signal)) return 0;
    if (signal == SIGKILL || signal == SIGSTOP) continue;
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    if (sigaction(signal, NULL, &action) != 0) continue;
    if (action.sa_handler != SIG_DFL) return 0;
  }
  return 1;
}

int th_kevent(int fd, const struct kevent *changes, int nchanges,
    struct kevent *events, int nevents, const struct timespec *timeout) {
  return kevent(fd, changes, nchanges, events, nevents, timeout);
}

size_t th_mach_port_descriptor_bytes(void) {
  return sizeof(mach_msg_port_descriptor_t);
}

size_t th_mach_ool_descriptor_bytes(void) {
  return sizeof(mach_msg_ool_descriptor_t);
}

size_t th_mach_guarded_port_descriptor_bytes(void) {
  return sizeof(mach_msg_guarded_port_descriptor_t);
}

uint8_t th_mach_descriptor_type(const void *bytes) {
  mach_msg_type_descriptor_t descriptor;
  memcpy(&descriptor, bytes, sizeof(descriptor));
  return descriptor.type;
}

int th_mach_receive_guarded_option(void) {
  return MACH_RCV_GUARDED_DESC;
}

kern_return_t th_mach_port_construct_receive(mach_port_t *name,
    mach_port_context_t context, uint32_t flags, mach_port_msgcount_t queue_limit) {
  mach_port_options_t options;
  memset(&options, 0, sizeof(options));
  options.flags = flags;
  options.mpl.mpl_qlimit = queue_limit;
  return mach_port_construct(mach_task_self(), &options, context, name);
}

kern_return_t th_mach_port_set_queue_limit(mach_port_t name,
    mach_port_msgcount_t queue_limit) {
  mach_port_limits_t limits;
  memset(&limits, 0, sizeof(limits));
  limits.mpl_qlimit = queue_limit;
  return mach_port_set_attributes(mach_task_self(), name, MACH_PORT_LIMITS_INFO,
      (mach_port_info_t)&limits, MACH_PORT_LIMITS_INFO_COUNT);
}

kern_return_t th_mach_port_queue_limit(mach_port_t name,
    mach_port_msgcount_t *queue_limit) {
  mach_port_limits_t limits;
  mach_msg_type_number_t count = MACH_PORT_LIMITS_INFO_COUNT;
  memset(&limits, 0, sizeof(limits));
  kern_return_t result = mach_port_get_attributes(mach_task_self(), name,
      MACH_PORT_LIMITS_INFO, (mach_port_info_t)&limits, &count);
  if (result != KERN_SUCCESS) return result;
  if (count != MACH_PORT_LIMITS_INFO_COUNT) return KERN_INVALID_ARGUMENT;
  *queue_limit = limits.mpl_qlimit;
  return KERN_SUCCESS;
}

void th_mach_audit_identity(const audit_token_t *token, th_audit_identity *identity) {
  identity->audit_user_id = audit_token_to_auid(*token);
  identity->effective_user_id = audit_token_to_euid(*token);
  identity->effective_group_id = audit_token_to_egid(*token);
  identity->real_user_id = audit_token_to_ruid(*token);
  identity->real_group_id = audit_token_to_rgid(*token);
  identity->process_id = audit_token_to_pid(*token);
  identity->process_version = audit_token_to_pidversion(*token);
  identity->audit_session_id = audit_token_to_asid(*token);
}

kern_return_t th_task_audit_identity(mach_port_t task, th_audit_identity *identity) {
  audit_token_t token;
  mach_msg_type_number_t count = TASK_AUDIT_TOKEN_COUNT;
  kern_return_t result = task_info(task, TASK_AUDIT_TOKEN,
      (task_info_t)&token, &count);
  if (result != KERN_SUCCESS) return result;
  if (count != TASK_AUDIT_TOKEN_COUNT) return KERN_INVALID_ARGUMENT;
  th_mach_audit_identity(&token, identity);
  return KERN_SUCCESS;
}

void th_mach_write_ool_descriptor(void *bytes, const th_mach_ool_descriptor *source) {
  mach_msg_ool_descriptor_t descriptor;
  memset(&descriptor, 0, sizeof(descriptor));
  descriptor.address = (void *)(uintptr_t)source->address;
  descriptor.deallocate = source->deallocate;
  descriptor.copy = source->copy;
  descriptor.type = MACH_MSG_OOL_DESCRIPTOR;
  descriptor.size = (mach_msg_size_t)source->size;
  memcpy(bytes, &descriptor, sizeof(descriptor));
}

void th_mach_read_ool_descriptor(const void *bytes, th_mach_ool_descriptor *result) {
  mach_msg_ool_descriptor_t descriptor;
  memcpy(&descriptor, bytes, sizeof(descriptor));
  result->address = (uint64_t)(uintptr_t)descriptor.address;
  result->size = descriptor.size;
  result->deallocate = descriptor.deallocate;
  result->copy = descriptor.copy;
  result->type = descriptor.type;
}

void th_mach_write_guarded_port_descriptor(void *bytes,
    const th_mach_guarded_port_descriptor *source) {
  mach_msg_guarded_port_descriptor_t descriptor;
  memset(&descriptor, 0, sizeof(descriptor));
  descriptor.context = source->context;
  descriptor.name = source->name;
  descriptor.flags = source->flags;
  descriptor.disposition = source->disposition;
  descriptor.type = source->type;
  memcpy(bytes, &descriptor, sizeof(descriptor));
}

void th_mach_read_guarded_port_descriptor(const void *bytes,
    th_mach_guarded_port_descriptor *result) {
  mach_msg_guarded_port_descriptor_t descriptor;
  memcpy(&descriptor, bytes, sizeof(descriptor));
  result->context = descriptor.context;
  result->name = descriptor.name;
  result->flags = descriptor.flags;
  result->disposition = descriptor.disposition;
  result->type = descriptor.type;
}

kern_return_t hcatch_hosted_exception_raise(mach_port_t port, mach_port_t thread,
    mach_port_t task, int exception, hosted_exception_data_t code,
    mach_msg_type_number_t count) {
  (void)port;
  th_exception event = {0};
  event.thread_port = thread;
  event.kind = exception;
  event.code = count > 0 ? code[0] : 0;
  event.subcode = count > 1 ? code[1] : 0;
  event.fault_address = exception == EXC_BAD_ACCESS ? event.subcode : 0;
  arm_thread_state64_t state;
  mach_msg_type_number_t words = ARM_THREAD_STATE64_COUNT;
  kern_return_t result = thread_get_state(thread, ARM_THREAD_STATE64,
      (thread_state_t)&state, &words);
  event.handling_error = result;
  int resume = 0;
  if (result == KERN_SUCCESS && (words != ARM_THREAD_STATE64_COUNT || count == 0 || !callback)) {
    event.handling_error = KERN_INVALID_ARGUMENT;
  } else if (result == KERN_SUCCESS) {
    thread_identifier_info_data_t identity;
    mach_msg_type_number_t identity_words = THREAD_IDENTIFIER_INFO_COUNT;
    event.handling_error = thread_info(thread, THREAD_IDENTIFIER_INFO, (thread_info_t)&identity,
        &identity_words);
    if (event.handling_error == KERN_SUCCESS &&
        (identity_words != THREAD_IDENTIFIER_INFO_COUNT || identity.thread_id == 0)) {
      event.handling_error = KERN_FAILURE;
    }
    if (event.handling_error == KERN_SUCCESS) {
      event.thread_id = identity.thread_id;
      event.pc = arm_thread_state64_get_pc(state);
      event.sp = arm_thread_state64_get_sp(state);
      for (int i = 0; i < 29; ++i) event.x[i] = state.__x[i];
      resume = callback(callback_context, &event);
    }
  }
  if (resume) {
    arm_thread_state64_set_pc_fptr(state, (void *)event.pc);
    arm_thread_state64_set_sp(state, event.sp);
    for (int i = 0; i < 29; ++i) state.__x[i] = event.x[i];
    result = thread_set_state(thread, ARM_THREAD_STATE64,
        (thread_state_t)&state, ARM_THREAD_STATE64_COUNT);
    event.handling_error = result;
  }
  if (!resume || result != KERN_SUCCESS) {
    if (will_terminate_callback) will_terminate_callback(callback_context, &event);
    result = th_terminate_task(task);
    if (termination_callback) termination_callback(callback_context, &event, result);
  }
  mach_port_deallocate(mach_task_self(), thread);
  mach_port_deallocate(mach_task_self(), task);
  return result;
}

int th_exception_stop_code(void) {
  return 0x7fffff01;
}

int th_exception_timeout_code(void) {
  return 0x7fffff02;
}

int th_exception_receive(mach_port_t port, mach_port_t control,
    mach_msg_timeout_t timeout, th_exception_callback handler,
    th_exception_will_terminate_callback will_terminate,
    th_exception_termination_callback terminated, void *context) {
  union { mach_msg_header_t header; uint8_t bytes[4096]; } request, reply;
  kern_return_t result = mach_msg(&request.header, MACH_RCV_MSG | MACH_RCV_TIMEOUT,
      0, sizeof(request), port, timeout, MACH_PORT_NULL);
  if (result == MACH_RCV_TIMED_OUT) return th_exception_timeout_code();
  if (result != KERN_SUCCESS) return result;
  if (control != MACH_PORT_NULL && request.header.msgh_local_port == control) {
    mach_msg_destroy(&request.header);
    return th_exception_stop_code();
  }
  callback = handler;
  will_terminate_callback = will_terminate;
  termination_callback = terminated;
  callback_context = context;
  boolean_t handled = hosted_exc_server(&request.header, &reply.header);
  callback = NULL;
  will_terminate_callback = NULL;
  termination_callback = NULL;
  callback_context = NULL;
  if (!handled) {
    mach_msg_destroy(&request.header);
    return KERN_INVALID_ARGUMENT;
  }
  result = mach_msg(&reply.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT,
      reply.header.msgh_size, 0, MACH_PORT_NULL, 100, MACH_PORT_NULL);
  if (result != KERN_SUCCESS) mach_msg_destroy(&reply.header);
  return result;
}

static exception_mask_t th_hosted_exception_mask(void) {
  return EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_ARITHMETIC |
      EXC_MASK_BREAKPOINT | EXC_MASK_SOFTWARE | EXC_MASK_GUARD;
}

static kern_return_t th_get_exception_ports(mach_port_t target, int task,
    exception_mask_t mask, exception_mask_t *masks, mach_msg_type_number_t *count,
    exception_handler_t *ports, exception_behavior_t *behaviors,
    thread_state_flavor_t *flavors) {
  return task ? task_get_exception_ports(target, mask, masks, count, ports, behaviors, flavors)
              : thread_get_exception_ports(target, mask, masks, count, ports, behaviors, flavors);
}

static kern_return_t th_set_exception_ports(mach_port_t target, int task,
    exception_mask_t mask, mach_port_t port, exception_behavior_t behavior,
    thread_state_flavor_t flavor) {
  return task ? task_set_exception_ports(target, mask, port, behavior, flavor)
              : thread_set_exception_ports(target, mask, port, behavior, flavor);
}

static void th_release_port_reference(mach_port_t port) {
  if (port == MACH_PORT_NULL) return;
  mach_port_type_t type = 0;
  if (mach_port_type(mach_task_self(), port, &type) == KERN_SUCCESS &&
      (type & MACH_PORT_TYPE_DEAD_NAME)) {
    mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_DEAD_NAME, -1);
  } else {
    mach_port_deallocate(mach_task_self(), port);
  }
}

static void th_release_saved_exception_ports(th_exception_port_state *state) {
  mach_msg_type_number_t count = state->count;
  if (count > EXC_TYPES_COUNT) count = EXC_TYPES_COUNT;
  for (mach_msg_type_number_t i = 0; i < count; ++i) {
    th_release_port_reference(state->ports[i]);
    state->ports[i] = MACH_PORT_NULL;
  }
}

int th_exception_install_mask(mach_port_t target, mach_port_t port, int task,
    exception_mask_t mask) {
  exception_behavior_t behavior = EXCEPTION_DEFAULT | MACH_EXCEPTION_CODES;
  return th_set_exception_ports(target, task, mask, port, behavior, ARM_THREAD_STATE64);
}

int th_exception_install(mach_port_t target, mach_port_t port, int task) {
  return th_exception_install_mask(target, port, task, th_hosted_exception_mask());
}

int th_exception_install_save(mach_port_t target, mach_port_t port, int task,
    th_exception_port_state *state) {
  memset(state, 0, sizeof(*state));
  state->target = target;
  state->task = task;
  state->count = EXC_TYPES_COUNT;
  exception_mask_t mask = th_hosted_exception_mask();
  kern_return_t result = th_get_exception_ports(target, task, mask, state->masks,
      &state->count, state->ports, state->behaviors, state->flavors);
  if (result != KERN_SUCCESS) {
    th_release_saved_exception_ports(state);
    return result;
  }

  result = mach_port_mod_refs(mach_task_self(), target, MACH_PORT_RIGHT_SEND, 1);
  if (result != KERN_SUCCESS) {
    th_release_saved_exception_ports(state);
    return result;
  }
  result = th_exception_install(target, port, task);
  if (result != KERN_SUCCESS) {
    mach_port_mod_refs(mach_task_self(), target, MACH_PORT_RIGHT_SEND, -1);
    th_release_saved_exception_ports(state);
    return result;
  }
  state->active = 1;
  return KERN_SUCCESS;
}

int th_exception_restore_saved(th_exception_port_state *state) {
  if (!state->active) return KERN_INVALID_ARGUMENT;
  exception_mask_t mask = th_hosted_exception_mask();
  exception_behavior_t behavior = EXCEPTION_DEFAULT | MACH_EXCEPTION_CODES;
  kern_return_t first = th_set_exception_ports(state->target, state->task, mask,
      MACH_PORT_NULL, behavior, ARM_THREAD_STATE64);

  mach_msg_type_number_t count = state->count;
  if (count > EXC_TYPES_COUNT) count = EXC_TYPES_COUNT;
  for (mach_msg_type_number_t i = 0; i < count; ++i) {
    if (!state->masks[i]) continue;
    kern_return_t result = th_set_exception_ports(state->target, state->task,
        state->masks[i], state->ports[i], state->behaviors[i], state->flavors[i]);
    if (first == KERN_SUCCESS) first = result;
  }

  th_release_saved_exception_ports(state);
  th_release_port_reference(state->target);
  state->active = 0;
  state->target = MACH_PORT_NULL;
  return first;
}

int th_exception_copy_handler(mach_port_t target, exception_mask_t mask, int task,
    mach_port_t *port) {
  exception_mask_t masks[EXC_TYPES_COUNT] = {0};
  exception_handler_t ports[EXC_TYPES_COUNT] = {0};
  exception_behavior_t behaviors[EXC_TYPES_COUNT] = {0};
  thread_state_flavor_t flavors[EXC_TYPES_COUNT] = {0};
  mach_msg_type_number_t count = EXC_TYPES_COUNT;
  *port = MACH_PORT_NULL;
  kern_return_t result = th_get_exception_ports(target, task, mask, masks,
      &count, ports, behaviors, flavors);
  if (result != KERN_SUCCESS) return result;
  if (count == 0) return KERN_SUCCESS;
  *port = ports[0];
  for (mach_msg_type_number_t i = 1; i < count && i < EXC_TYPES_COUNT; ++i) {
    th_release_port_reference(ports[i]);
  }
  return KERN_SUCCESS;
}

/* The interval creation entry is exported by the system workgroup library but
 * omitted from its public header; the rest of the workgroup interface is in
 * <os/workgroup.h>. Its arguments are the name, clock and attributes. */
extern os_workgroup_interval_t os_workgroup_interval_create(const char *,
    os_clockid_t, os_workgroup_attr_t);

struct th_workgroup_join_token_box {
  os_workgroup_join_token_s token;
  void *group;
  struct th_workgroup_join_token_box *next;
};

static _Thread_local struct th_workgroup_join_token_box *active_workgroup_memberships;

void *th_workgroup_interval_create(const char *name, int *error) {
  errno = 0;
  os_workgroup_interval_t group = os_workgroup_interval_create(
      name, OS_CLOCK_MACH_ABSOLUTE_TIME, NULL);
  *error = group ? 0 : errno;
  return (void *)group;
}

void th_workgroup_interval_destroy(void *group) {
  if (!group) return;
  os_workgroup_cancel((os_workgroup_t)group);
  os_release(group);
}

int th_workgroup_interval_join(void *group, th_workgroup_join_token_t *out) {
  struct th_workgroup_join_token_box *box = calloc(1, sizeof(*box));
  if (!box) return ENOMEM;
  int result = os_workgroup_join((os_workgroup_t)group, &box->token);
  if (result != 0) {
    free(box);
    *out = NULL;
    return result;
  }
  box->group = group;
  box->next = active_workgroup_memberships;
  active_workgroup_memberships = box;
  *out = box;
  return 0;
}

void th_workgroup_interval_leave(void *group, th_workgroup_join_token_t token) {
  if (!token) return;
  struct th_workgroup_join_token_box *box = token;
  os_workgroup_leave((os_workgroup_t)group, &box->token);
  struct th_workgroup_join_token_box **link = &active_workgroup_memberships;
  while (*link) {
    if (*link == box) {
      *link = box->next;
      break;
    }
    link = &(*link)->next;
  }
  free(box);
}

int th_workgroup_interval_is_member(void *group) {
  for (struct th_workgroup_join_token_box *box = active_workgroup_memberships;
      box; box = box->next) {
    if (box->group == group) return 1;
  }
  return 0;
}

int th_workgroup_interval_start(void *group, uint64_t start, uint64_t deadline) {
  return os_workgroup_interval_start((os_workgroup_interval_t)group, start, deadline, NULL);
}

int th_workgroup_interval_update(void *group, uint64_t deadline) {
  return os_workgroup_interval_update((os_workgroup_interval_t)group, deadline, NULL);
}

int th_workgroup_interval_finish(void *group) {
  return os_workgroup_interval_finish((os_workgroup_interval_t)group, NULL);
}

void th_workgroup_interval_cancel(void *group) {
  os_workgroup_cancel((os_workgroup_t)group);
}

int th_workgroup_interval_testcancel(void *group) {
  return os_workgroup_testcancel((os_workgroup_t)group) ? 1 : 0;
}

int th_initialize_worker(void) {
  return pthread_set_qos_class_self_np(QOS_CLASS_BACKGROUND, 0);
}

void th_release_policy(th_scheduling_state *state) {
  if (state->override) pthread_override_qos_class_end_np(state->override);
  state->override = NULL;
}

int th_apply_policy(pthread_t thread, th_scheduling_state *state, int policy,
    uint64_t period, uint64_t computation, uint64_t constraint) {
  mach_timebase_info_data_t scale;
  mach_timebase_info(&scale);
  __uint128_t p = (__uint128_t)period * scale.denom / scale.numer;
  __uint128_t c = (__uint128_t)computation * scale.denom / scale.numer;
  __uint128_t deadline = (__uint128_t)constraint * scale.denom / scale.numer;
  if (policy < 0 || policy > 5 || (policy != 1 && (period || computation || constraint))) return EINVAL;
  if (policy == 1 && (!c || c > deadline || deadline > p || p > UINT32_MAX)) return EINVAL;
  if (state->realtime && policy != 1) {
    int result = thread_policy_set(pthread_mach_thread_np(thread), THREAD_STANDARD_POLICY, NULL, 0);
    if (result != KERN_SUCCESS) return result;
    state->realtime = 0;
  }
  qos_class_t qos = policy == 0 ? QOS_CLASS_USER_INTERACTIVE :
      policy == 4 ? QOS_CLASS_USER_INITIATED : policy == 5 ? QOS_CLASS_UTILITY :
      policy == 3 ? QOS_CLASS_BACKGROUND : QOS_CLASS_DEFAULT;
  pthread_override_t override = pthread_override_qos_class_start_np(thread, qos, 0);
  if (!override) return errno ? errno : EINVAL;
  th_release_policy(state);
  state->override = override;
  if (policy != 1) return 0;
  thread_time_constraint_policy_data_t time_constraint = {
      .period = (uint32_t)p, .computation = (uint32_t)c,
      .constraint = (uint32_t)deadline, .preemptible = TRUE};
  int result = thread_policy_set(pthread_mach_thread_np(thread), THREAD_TIME_CONSTRAINT_POLICY,
      (thread_policy_t)&time_constraint, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
  if (result == KERN_SUCCESS) state->realtime = 1;
  return result;
}

int th_read_time_constraint(pthread_t thread, uint64_t *period,
    uint64_t *computation, uint64_t *constraint) {
  thread_time_constraint_policy_data_t policy;
  mach_msg_type_number_t count = THREAD_TIME_CONSTRAINT_POLICY_COUNT;
  boolean_t get_default = FALSE;
  kern_return_t result = thread_policy_get(pthread_mach_thread_np(thread),
      THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&policy, &count, &get_default);
  if (result != KERN_SUCCESS) return result;
  if (count != THREAD_TIME_CONSTRAINT_POLICY_COUNT) return KERN_INVALID_ARGUMENT;
  mach_timebase_info_data_t scale;
  mach_timebase_info(&scale);
  *period = (uint64_t)((__uint128_t)policy.period * scale.numer / scale.denom);
  *computation = (uint64_t)((__uint128_t)policy.computation * scale.numer / scale.denom);
  *constraint = (uint64_t)((__uint128_t)policy.constraint * scale.numer / scale.denom);
  return KERN_SUCCESS;
}

__attribute__((noinline)) void th_deliberate_fault(void) {
  *(volatile uint64_t *)(uintptr_t)0x1000 = 42;
}
