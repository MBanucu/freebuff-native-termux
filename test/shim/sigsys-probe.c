/*
 * Test fixture for shim-test.sh: install a seccomp filter that traps two
 * syscalls Bun 1.3.x issues directly, then call them.  The shim's SIGSYS
 * handler must turn both traps into ENOSYS; without it the kernel kills the
 * process with SIGSYS (159).
 *
 * Linux-only: the filter is the same SECCOMP_RET_TRAP policy Android uses for
 * app processes.  Other hosts report a skip.
 */

#if defined(__linux__) && (defined(__x86_64__) || defined(__aarch64__))
#include <sys/syscall.h>
#endif

#if defined(__linux__) && (defined(__x86_64__) || defined(__aarch64__)) && \
    defined(SYS_statx) && defined(SYS_pidfd_open)

#include <errno.h>
#include <fcntl.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <signal.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#if defined(__x86_64__)
#define AUDIT_ARCH_NATIVE AUDIT_ARCH_X86_64
#else
#define AUDIT_ARCH_NATIVE AUDIT_ARCH_AARCH64
#endif

static void ignore_sigsys(int signo, siginfo_t *info, void *context)
{
    (void)signo;
    (void)info;
    (void)context;
}

int main(int argc, char **argv)
{
    struct sock_filter filter[] = {
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS,
                 offsetof(struct seccomp_data, arch)),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, AUDIT_ARCH_NATIVE, 1, 0),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_KILL_PROCESS),
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS,
                 offsetof(struct seccomp_data, nr)),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_statx, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_TRAP),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_pidfd_open, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_TRAP),
#if defined(__x86_64__)
        /* The legacy path calls the x86_64 shim translates to *at variants. */
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_access, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_TRAP),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_stat, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_TRAP),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_mkdir, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_TRAP),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_rmdir, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_TRAP),
#endif
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW),
    };
    struct sock_fprog program = {
        .len = (unsigned short)(sizeof(filter) / sizeof(filter[0])),
        .filter = filter,
    };
    long rc;

#if !defined(__x86_64__)
    if (argc > 1 && strcmp(argv[1], "--legacy") == 0) {
        puts("SKIP: legacy *at translation is x86_64-only");
        return 77;
    }
#endif

    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0 ||
        prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &program) != 0) {
        perror("seccomp");
        return 1;
    }

    if (argc > 1 && strcmp(argv[1], "--override") == 0) {
        /* Bun 1.3.x installs a SA_RESETHAND SIGSYS handler for spawnSync.  The
         * shim must keep its own handler installed instead; without the shim
         * the first trap returns the syscall number and the reset kills the
         * process on the second one. */
        struct sigaction sa;
        memset(&sa, 0, sizeof(sa));
        sa.sa_sigaction = ignore_sigsys;
        sa.sa_flags = SA_SIGINFO | SA_RESETHAND;
        if (sigaction(SIGSYS, &sa, NULL) != 0) {
            perror("sigaction");
            return 1;
        }
    }

    errno = 0;
    rc = syscall(SYS_statx, AT_FDCWD, ".", 0, 0, 0);
    printf("statx=%ld errno=%d\n", rc, errno);

    errno = 0;
    rc = syscall(SYS_pidfd_open, getpid(), 0);
    printf("pidfd_open=%ld errno=%d\n", rc, errno);

#if defined(__x86_64__)
    if (argc > 1 && strcmp(argv[1], "--legacy") == 0) {
        char dir[64];
        struct stat st;

        snprintf(dir, sizeof(dir), "/tmp/freebuff-shim-legacy-%ld",
                 (long)getpid());
        (void)syscall(SYS_rmdir, dir);

        errno = 0;
        rc = syscall(SYS_access, "/", F_OK);
        printf("access=%ld errno=%d\n", rc, errno);

        errno = 0;
        rc = syscall(SYS_stat, ".", &st);
        printf("stat=%ld errno=%d\n", rc, errno);

        errno = 0;
        rc = syscall(SYS_mkdir, dir, 0700);
        printf("mkdir=%ld errno=%d\n", rc, errno);

        (void)syscall(SYS_rmdir, dir);
    }
#endif

    return 0;
}

#else

#include <stdio.h>
#include <string.h>

static void ignore_sigsys(int signo, siginfo_t *info, void *context)
{
    (void)signo;
    (void)info;
    (void)context;
}

int main(int argc, char **argv)
{
    puts("SKIP: the seccomp trap probe needs Linux x86_64 or aarch64");
    return 77;
}

#endif
