/* Tarwin section 29.3 step 3: the rv64 soft-reboot trampoline's predictor
 * overwrite form. These are assembly-time constants rather than data because
 * the copied trampoline uses no memory. The probe includes the same file so
 * retired-instruction evidence follows the implemented form instead of
 * restating it in a second place. */
.equ TARWIN_RV64_SOFT_REBOOT_BRANCH_HISTORY, 256
.equ TARWIN_RV64_SOFT_REBOOT_RETURN_STACK, 64
