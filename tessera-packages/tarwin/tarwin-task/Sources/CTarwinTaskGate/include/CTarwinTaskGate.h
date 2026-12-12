#ifndef CTarwinTaskGate_h
#define CTarwinTaskGate_h

#include <stdint.h>
#include <pthread.h>
#include <pthread/qos.h>

void tarwin_task_gate_entry(void);
void tarwin_task_tls_entry(void);

typedef struct {
  pthread_override_t override;
  int realtime;
  uint32_t realtime_period_units;
  uint32_t realtime_computation_units;
  uint32_t realtime_constraint_units;
} tarwin_task_scheduling_state;

int tarwin_task_apply_policy(pthread_t thread, tarwin_task_scheduling_state *state,
    uint32_t policy, uint64_t period, uint64_t computation, uint64_t constraint);
void tarwin_task_release_policy(tarwin_task_scheduling_state *state);

#endif
