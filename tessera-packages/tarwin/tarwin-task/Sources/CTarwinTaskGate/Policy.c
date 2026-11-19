#include "include/CTarwinTaskGate.h"

#include <errno.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <pthread/qos.h>

static int scaled_nanos(uint64_t value, uint32_t *out) {
  mach_timebase_info_data_t scale;
  if (mach_timebase_info(&scale) != KERN_SUCCESS || scale.numer == 0) return EINVAL;
  __uint128_t scaled = (__uint128_t)value * scale.denom / scale.numer;
  if (scaled > UINT32_MAX) return EINVAL;
  *out = (uint32_t)scaled;
  return 0;
}

void tarwin_task_release_policy(tarwin_task_scheduling_state *state) {
  if (state->override) {
    pthread_override_qos_class_end_np(state->override);
    state->override = NULL;
  }
  state->realtime = 0;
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
  if (policy == 1) {
    thread_time_constraint_policy_data_t requested = {
        .period = scaled_period, .computation = scaled_computation,
        .constraint = scaled_constraint, .preemptible = TRUE};
    result = thread_policy_set(port, THREAD_TIME_CONSTRAINT_POLICY,
        (thread_policy_t)&requested, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
  } else if (state->realtime) {
    result = thread_policy_set(port, THREAD_STANDARD_POLICY, NULL, 0);
  }
  if (result != KERN_SUCCESS) {
    pthread_override_qos_class_end_np(next);
    return result;
  }
  if (state->override) pthread_override_qos_class_end_np(state->override);
  state->override = next;
  state->realtime = policy == 1;
  return 0;
}
