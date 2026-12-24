/*
 * lhd_shim.c - LD_PRELOAD shim to run Samsung's stock lhd (bionic, from the
 * device's vendor partition) on a mainline Linux userspace.
 *
 * - Time: bionic's vDSO lookup misreads the mainline vdso data page and
 *   busy-spins (observed by the t2s project), so time calls go straight to
 *   the kernel with raw syscalls.
 * - Wakelocks: libhardware_legacy talks to Android's ISystemSuspend service
 *   over binder, which does not exist here; lhd only needs the calls to
 *   succeed.
 *
 * Freestanding on purpose (no NDK): built with
 *   clang --target=aarch64-linux-android30 -shared -fPIC -nostdlib
 * against the device's own libc.so.
 */
struct kernel_timespec { long tv_sec; long tv_nsec; };
struct kernel_timeval { long tv_sec; long tv_usec; };

extern int *__errno(void);

#define NR_CLOCK_GETTIME 113
#define NR_GETTIMEOFDAY 169
#define CLOCK_REALTIME 0

static long raw_syscall2(long nr, long a0, long a1)
{
	register long x8 __asm__("x8") = nr;
	register long x0 __asm__("x0") = a0;
	register long x1 __asm__("x1") = a1;

	__asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1) : "memory");
	return x0;
}

static int ret_errno(long r)
{
	if (r < 0 && r > -4096) {
		*__errno() = (int)-r;
		return -1;
	}
	return (int)r;
}

int clock_gettime(int clk, struct kernel_timespec *ts)
{
	return ret_errno(raw_syscall2(NR_CLOCK_GETTIME, clk, (long)ts));
}

int gettimeofday(struct kernel_timeval *tv, void *tz)
{
	return ret_errno(raw_syscall2(NR_GETTIMEOFDAY, (long)tv, (long)tz));
}

long time(long *t)
{
	struct kernel_timespec ts;

	if (clock_gettime(CLOCK_REALTIME, &ts) < 0)
		return -1;
	if (t)
		*t = ts.tv_sec;
	return ts.tv_sec;
}

int acquire_wake_lock(int lock, const char *id)
{
	(void)lock;
	(void)id;
	return 0;
}

int release_wake_lock(const char *id)
{
	(void)id;
	return 0;
}
