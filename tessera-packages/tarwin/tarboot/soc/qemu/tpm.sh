# Sourced by run.sh and slots.sh: reach the harness TPM while no machine runs.

# tpm_offline <work directory> <soc_chain.py command> [<argument>...]
# runs one soc_chain.py TPM command (provision, state, update) against the
# TPM state in <work directory>/tpm, as the factory or the running system
# would, and leaves the state stored.
tpm_offline() {
  tpm_work=$1 tpm_command=$2
  shift 2
  rm -f "$tpm_work/tpm.data"
  swtpm socket --tpm2 --tpmstate dir="$tpm_work/tpm" \
    --server type=unixio,path="$tpm_work/tpm.data" \
    --flags not-need-init --daemon --pid file="$tpm_work/tpm.pid"
  while [ ! -S "$tpm_work/tpm.data" ]; do sleep 0.1; done
  python3 "$here/soc_chain.py" "$tpm_command" "$tpm_work/tpm.data" "$@"
  kill "$(cat "$tpm_work/tpm.pid")" 2>/dev/null || true
  while kill -0 "$(cat "$tpm_work/tpm.pid" 2>/dev/null)" 2>/dev/null; do sleep 0.1; done
}
