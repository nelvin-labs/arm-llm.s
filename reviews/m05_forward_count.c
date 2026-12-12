/* Dev-only instrumentation of the real CLI workload; no runtime library. */
#include "llm_api.h"
static uint64_t calls;
extern uint64_t __real_llm_forward(const LlmModel *, LlmState *, uint64_t, uint64_t);
extern void __real_sys_exit_group(uint64_t);
uint64_t __wrap_llm_forward(const LlmModel *m,LlmState *s,uint64_t t,uint64_t p) {
    calls++;
    return __real_llm_forward(m,s,t,p);
}
void __wrap_sys_exit_group(uint64_t status) {
    llm_puts(2,"REVIEW_FORWARD_CALLS=");
    llm_put_u64(2,calls);
    llm_puts(2,"\n");
    __real_sys_exit_group(status);
    for (;;) {}
}
