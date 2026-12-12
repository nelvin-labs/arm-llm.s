/* Independent partition-first reduction oracle, mixed guard placements, read-only
 * inputs and ABI checks. Dev-only; all mappings are private fixtures. */
#define _GNU_SOURCE
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include "llm_api.h"
typedef struct { void *map, *data; size_t len, bytes; float *p; } Buffer;
static Buffer buffer(size_t count, int end) {
    size_t page = (size_t)sysconf(_SC_PAGESIZE), size = count * sizeof(float);
    size_t bytes = ((size + page - 1) / page + 1) * page;
    void *map = mmap(NULL, bytes + 2*page, PROT_NONE, MAP_ANONYMOUS | MAP_PRIVATE, -1, 0);
    if (map == MAP_FAILED || mprotect((char *)map + page, bytes, PROT_READ | PROT_WRITE)) exit(2);
    Buffer b = {map, (char *)map + page, bytes + 2*page, bytes, NULL};
    b.p = (float *)((char *)b.data + (end ? bytes-size : 0));
    return b;
}
static void release(Buffer b) { if (munmap(b.map,b.len)) exit(2); }
static uint32_t state = 0x31415926;
static float value(void) {
    state ^= state << 13; state ^= state >> 17; state ^= state << 5;
    uint32_t bits = (state & 0x807fffff) | ((uint32_t)(120 + state%14) << 23);
    float f; memcpy(&f,&bits,4); return f;
}
static float expected(const float *w, const float *x, size_t n, unsigned A) {
    float p[4][4] = {{0}};
    /* Visit one partition to completion rather than simulating the assembly's
     * vector loop. Within each partition preserve the required FMA order. */
    for (unsigned a=0;a<A;a++)
        for (unsigned lane=0;lane<4;lane++)
            for (size_t j=4*a+lane;j<4*(n/4);j+=4*A)
                p[a][lane]=fmaf(w[j],x[j],p[a][lane]);
    float lane[4];
    for (unsigned l=0;l<4;l++) {
        if (A==1) lane[l]=p[0][l];
        else if (A==2) lane[l]=p[0][l]+p[1][l];
        else lane[l]=(p[0][l]+p[1][l])+(p[2][l]+p[3][l]);
    }
    float sum=(lane[0]+lane[1])+(lane[2]+lane[3]);
    for (size_t j=4*(n/4);j<n;j++) sum=fmaf(w[j],x[j],sum);
    return sum;
}
static unsigned cases;
static int one(size_t n,size_t d,int mode,int special,unsigned A) {
    Buffer x=buffer(n,mode&1), w=buffer(n*d,(mode>>1)&1), o=buffer(d,(mode>>2)&1);
    static const float edge[] = {0.0f,-0.0f,0x1p-149f,-0x1p-149f,0x1p-126f,
        -0x1p-126f,1.0f,-1.0f,0x1p24f,-0x1p24f,1e30f,-1e30f,INFINITY,-INFINITY,NAN};
    for (size_t j=0;j<n;j++) x.p[j]=special ? edge[j%15] : value();
    for (size_t j=0;j<n*d;j++) w.p[j]=special ? edge[(j*7+3)%15] : value();
    float *want=calloc(d+1,sizeof(float));
    if (!want) exit(2);
    for (size_t i=0;i<d;i++) want[i]=expected(w.p+i*n,x.p,n,A);
    if (mprotect(x.data,x.bytes,PROT_READ) || mprotect(w.data,w.bytes,PROT_READ)) exit(2);
    uint64_t args[8]={(uintptr_t)o.p,(uintptr_t)x.p,(uintptr_t)w.p,n,d}, out[4];
    const double fp[8]={0};
    abi_violations=0;
    abi_call_regs(llm_matmul,args,fp,out);
    int okay=abi_violations==0;
    for (size_t i=0;i<d;i++)
        if (!(memcmp(o.p+i,want+i,4)==0 || (isnan(o.p[i]) && isnan(want[i])))) okay=0;
    if (!okay) fprintf(stderr,"FAIL n=%zu d=%zu placement=%d special=%d A=%u ABI=%llu\n",
        n,d,mode,special,A,(unsigned long long)abi_violations);
    release(x);release(w);release(o);free(want);cases++;
    return okay;
}
int main(int argc,char **argv) {
    if (argc!=2) return 2;
    unsigned A=(unsigned)atoi(argv[1]);
    if (A!=1 && A!=2 && A!=4) return 2;
    const size_t ns[]={0,1,2,3,4,5,7,8,9,11,15,16,17,23,24,25,31,32,33,47,63,64,65,95,127,129,257,513};
    const size_t ds[]={0,1,2,3,4,5,7};
    unsigned failures=0;
    for (unsigned i=0;i<sizeof ns/sizeof ns[0];i++)
        for (unsigned j=0;j<sizeof ds/sizeof ds[0];j++)
            for (int mode=0;mode<8;mode++) failures+=!one(ns[i],ds[j],mode,0,A);
    for (unsigned n=0;n<40;n++) failures+=!one(n,5,n%8,1,A);
    printf("INDEPENDENT_MATMUL A=%u cases=%u failures=%u (finite bit equality; NaNs by class)\n",A,cases,failures);
    return !!failures;
}
