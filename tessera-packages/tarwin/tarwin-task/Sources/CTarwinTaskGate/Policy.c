#include "include/CTarwinTaskGate.h"

#include <errno.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <pthread/qos.h>

static int scaled_nanos(uint64_t value, uint32_t *out) {
  mach_timebase_info_data_t scale;
  if (mach_timebase_info(&scale) != KERN_SUCCESS || !scale.numer || !scale.denom) return EINVAL;
  __uint128_t units = (__uint128_t)value * scale.denom;
  // XNU stores Mach absolute-time units rather than nanoseconds. A truncated
  // conversion would make the applied realtime contract differ from the exact
  // nanosecond contract carried by the command, so inexact values are
  // unsupported by this host rather than silently approximated.
  if (units % scale.numer) return KERN_NOT_SUPPORTED;
  __uint128_t scaled = units / scale.numer;
  if (scaled > UINT32_MAX) return KERN_NOT_SUPPORTED;
  *out = (uint32_t)scaled;
  return 0;
}

void tarwin_task_release_policy(tarwin_task_scheduling_state *state) {
  if (state->override) {
    pthread_override_qos_class_end_np(state->override);
    state->override = NULL;
  }
  state->realtime = 0;
  state->realtime_period_units = 0;
  state->realtime_computation_units = 0;
  state->realtime_constraint_units = 0;
}

int tarwin_task_apply_policy(pthread_t thread, tarwin_task_scheduling_state *state,
    uint32_t policy, uint64_t period, uint64_t computation, uint64_t constraint) {
  if (!thread || !state || policy > 5) return EINVAL;
  if (policy != 1 && (period || computation || constraint)) return EINVAL;
  uint32_t scaled_period = 0, scaled_computation = 0, scaled_constraint = 0;
  if (policy == 1) {
    int invalid = scaled_nanos(period, &scaled_period);
    if (!invalid) invalid = scaled_nanos(computation, &scaled_computation);
    if (!invalid) invalid = scaled_nanos(constraint, &scaled_constraint);
    if (computation > constraint || constraint > period) return EINVAL;
    if (invalid || !scaled_computation) return KERN_NOT_SUPPORTED;
    if (scaled_computation > scaled_constraint || scaled_constraint > scaled_period) return EINVAL;
    // XNU otherwise silently increases computation to half the constraint.
    if (scaled_computation < scaled_constraint / 2) return KERN_NOT_SUPPORTED;
  }
  mach_port_t port = pthread_mach_thread_np(thread);
  qos_class_t qos = policy == 0 ? QOS_CLASS_USER_INTERACTIVE :
      policy == 4 ? QOS_CLASS_USER_INITIATED : policy == 5 ? QOS_CLASS_UTILITY :
      policy == 3 ? QOS_CLASS_BACKGROUND : QOS_CLASS_DEFAULT;
  pthread_override_t next = pthread_override_qos_class_start_np(thread, qos, 0);
  if (!next) return errno ? errno : EINVAL;
  int result = KERN_SUCCESS;
  thread_time_constraint_policy_data_t requested = {
      .period = scaled_period, .computation = scaled_computation,
      .constraint = scaled_constraint, .preemptible = TRUE};
  if (policy == 1) {
    result = thread_policy_set(port, THREAD_TIME_CONSTRAINT_POLICY,
        (thread_policy_t)&requested, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
  } else if (state->realtime) {
    result = thread_policy_set(port, THREAD_STANDARD_POLICY, NULL, 0);
  }
  if (result != KERN_SUCCESS) {
    pthread_override_qos_class_end_np(next);
    return result;
  }
  if (policy == 1) {
    thread_time_constraint_policy_data_t actual = {0, 0, 0, FALSE};
    mach_msg_type_number_t count = THREAD_TIME_CONSTRAINT_POLICY_COUNT;
    boolean_t get_default = FALSE;
    kern_return_t read = thread_policy_get(port, THREAD_TIME_CONSTRAINT_POLICY,
        (thread_policy_t)&actual, &count, &get_default);
    int exact = read == KERN_SUCCESS && count == THREAD_TIME_CONSTRAINT_POLICY_COUNT &&
        !get_default && actual.period == requested.period &&
        actual.computation == requested.computation &&
        actual.constraint == requested.constraint && actual.preemptible == TRUE;
    if (!exact) {
      // XNU accepted the write but does not hold the exact contract. Restore
      // the owner's prior realtime state, or standard scheduling when there
      // was none, before reporting refusal so a success reply is never issued
      // for approximate or foreign scheduling evidence.
      kern_return_t rollback;
      if (state->realtime) {
        thread_time_constraint_policy_data_t old = {
            .period = state->realtime_period_units,
            .computation = state->realtime_computation_units,
            .constraint = state->realtime_constraint_units,
            .preemptible = TRUE};
        rollback = thread_policy_set(port, THREAD_TIME_CONSTRAINT_POLICY,
            (thread_policy_t)&old, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
      } else {
        rollback = thread_policy_set(port, THREAD_STANDARD_POLICY, NULL, 0);
      }
      pthread_override_qos_class_end_np(next);
      return rollback == KERN_SUCCESS ? KERN_NOT_SUPPORTED : KERN_FAILURE;
    }
  }
  if (state->override) pthread_override_qos_class_end_np(state->override);
  state->override = next;
  state->realtime = policy == 1;
  state->realtime_period_units = policy == 1 ? scaled_period : 0;
  state->realtime_computation_units = policy == 1 ? scaled_computation : 0;
  state->realtime_constraint_units = policy == 1 ? scaled_constraint : 0;
  return 0;
}
