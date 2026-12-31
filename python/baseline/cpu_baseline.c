/* D-04 C11 single-thread double reference, S1.0 RC1 collaboration rev3.
 * Input: width height x_min y_min x_step y_step max_iter output.u16le
 * Raw coordinates are signed Q4.20. Output is row-major u16 little endian.
 * Build: gcc -std=c11 -O2 -fno-fast-math -ffp-contract=off
 *             -fexcess-precision=standard -Wall -Wextra cpu_baseline.c -o cpu_baseline
 */
#ifndef _WIN32
#define _POSIX_C_SOURCE 200809L
#endif
#include <errno.h>
#include <float.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <time.h>
#endif

#if FLT_RADIX != 2 || DBL_MANT_DIG != 53 || DBL_MAX_EXP != 1024
#error "D-04 requires IEEE binary64 double"
#endif

#define SCALE INT64_C(1048576)
#define LIMIT (INT64_C(3) * SCALE)

static int parse_int(const char *s, int64_t *out) {
    char *end;
    errno = 0;
    long long val = strtoll(s, &end, 10);
    if (errno || end == s || *end) return 0;
    *out = (int64_t)val;
    return 1;
}

/* Monotonic wall-clock time. Windows QPC; POSIX CLOCK_MONOTONIC on ARM/Linux. */
static int now_seconds(double *out) {
#ifdef _WIN32
    LARGE_INTEGER f, c;
    if (!QueryPerformanceFrequency(&f) || !QueryPerformanceCounter(&c) || f.QuadPart <= 0)
        return 0;
    *out = (double)c.QuadPart / (double)f.QuadPart;
#else
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) return 0;
    *out = (double)t.tv_sec + (double)t.tv_nsec * 1e-9;
#endif
    return 1;
}

static uint16_t mandelbrot_double(int64_t cx_raw, int64_t cy_raw, uint32_t M) {
    const double cx = (double)cx_raw / (double)SCALE;
    const double cy = (double)cy_raw / (double)SCALE;
    double x = 0.0, y = 0.0;
    uint32_t n = 0; /* No u16 counter wrap at M=65535. */
    while (n < M) {
        const double A = x*x, B = y*y, C = x*y;
        if (A+B > 4.0) break;
        const double nx = (A-B)+cx;
        const double ny = (2.0*C)+cy;
        x=nx; y=ny; ++n;
    }
    return (uint16_t)n;
}

int main(int argc, char **argv) {
    int64_t a[7];
    if (argc != 9) {
        fprintf(stderr,"usage: %s width height x_min y_min x_step y_step max_iter output.u16le\n",argv[0]);
        return 2;
    }
    for (int i=0;i<7;i++) if (!parse_int(argv[i+1],&a[i])) {
        fprintf(stderr,"invalid integer argument %d\n",i+1); return 2;
    }
    const int64_t w=a[0], h=a[1], xmin=a[2], ymin=a[3], dx=a[4], dy=a[5], M=a[6];
    if (w<1 || w>4096 || h<1 || h>4096 || w*h>65536 || M<1 || M>65535) {
        fprintf(stderr,"invalid dimensions or max_iter\n"); return 2;
    }
    for (int i=2;i<=5;i++) if (a[i]<-8388608 || a[i]>8388607) {
        fprintf(stderr,"raw input outside signed 24-bit range\n"); return 2;
    }
    const int64_t xmax=xmin+(w-1)*dx, ymax=ymin+(h-1)*dy;
    if (xmin<-LIMIT || xmin>LIMIT || xmax<-LIMIT || xmax>LIMIT ||
        ymin<-LIMIT || ymin>LIMIT || ymax<-LIMIT || ymax>LIMIT) {
        fprintf(stderr,"coordinate endpoint outside [-3,3]\n"); return 2;
    }
    const size_t P=(size_t)(w*h);
    uint16_t *out=malloc(P*sizeof(*out));
    if (!out) { fprintf(stderr,"allocation failed\n"); return 1; }
    double start,end;
    if (!now_seconds(&start)) { free(out); return 1; }
    for (size_t id=0;id<P;id++) {
        int64_t row=(int64_t)(id/(size_t)w), col=(int64_t)(id%(size_t)w);
        out[id]=mandelbrot_double(xmin+col*dx,ymin+row*dy,(uint32_t)M);
    }
    if (!now_seconds(&end) || end<start) { free(out); return 1; }

    /* Read and serialize every result outside the core timing. */
    FILE *f=fopen(argv[8],"wb");
    if (!f) { perror("output"); free(out); return 1; }
    uint64_t T=0,H=0; int failed=0;
    for (size_t id=0;id<P;id++) {
        unsigned char bytes[2]={(unsigned char)(out[id]&255u),(unsigned char)(out[id]>>8)};
        T+=out[id]; H+=(uint64_t)(id+1)*out[id];
        if (fwrite(bytes,1,2,f)!=2) { failed=1; break; }
    }
    if (fclose(f)!=0) failed=1;
    free(out);
    if (failed) { fprintf(stderr,"output write failed\n"); return 1; }
    printf("{\"P\":%zu,\"T\":%" PRIu64 ",\"H\":%" PRIu64 ",\"host_compute_seconds\":%.9f}\n",
           P,T,H,end-start);
    return 0;
}
