/*
 * freebuff-native-spawn-shim.c
 *
 * Workaround for CodebuffAI/freebuff#1688.
 *
 * freebuff re-execs itself to run its "terminal command broker", using
 * `process.execPath` as the executable.  When the CLI is started through an ELF
 * interpreter (glibc-runner on Termux, `ld.so --library-path … freebuff`), the
 * kernel's main executable is the loader, so `process.execPath` is
 * `…/glibc/lib/ld-linux-aarch64.so.1`.  The broker then becomes
 *
 *     ld.so --terminal-command-broker
 *     ld.so: unrecognized option '--terminal-command-broker'
 *
 * which exits without writing its result file; the parent reports
 * "terminal command broker protocol response was missing" and no shell tool can
 * run.  The same `dirname(process.execPath)` assumption also breaks ripgrep
 * extraction (worked around separately with CODEBUFF_RG_PATH).
 *
 * This shim is loaded into the freebuff process with LD_PRELOAD.  It rewrites
 * that one exec into
 *
 *     ld.so --library-path <libdir> <binary> --terminal-command-broker
 *
 * and strips LD_PRELOAD from every child's environment, so bionic Termux
 * binaries (sh, git, rg, …) can start normally.  Nothing else is touched, and
 * the freebuff binary itself stays pristine.
 *
 * Configuration comes from the wrapper's environment:
 *   FREEBUFF_NATIVE_LOADER   absolute path of the glibc loader
 *   FREEBUFF_NATIVE_LIBDIR   directory passed to the loader as --library-path
 *   FREEBUFF_NATIVE_BINARY   absolute path of the pristine freebuff binary
 *   FREEBUFF_SHIM_LOG        optional file to append diagnostics to
 *   FREEBUFF_SHIM_TRACE      if set (and a log is configured), append every
 *                            exec path, which is how you confirm that the shim
 *                            is interposing the real freebuff process
 *
 * It also bridges Android's app seccomp policy.  SIGSYS traps for the syscalls
 * Bun 1.3.x still issues directly (statx, pidfd_open, openat2, fchmodat2) are
 * returned as ENOSYS, because a signal that arrives while a thread blocks
 * SIGSYS is fatal and Bun's own errno fallbacks never run.  On x86_64 the
 * policy also traps legacy path calls (access, mkdir, stat, ...) that glibc and
 * Bun still use; the handler rewrites those to their *at equivalents in the
 * signal frame so the kernel re-executes them.  aarch64 uses the *at calls
 * already.  The pristine binary and its fallback paths are untouched.  Bun
 * 1.4.4 made the statx part of this change in its own startup code.
 *
 * Built freestanding (no libc headers): Termux's compiler ships bionic headers
 * for the Android target, and the glibc-targeted build must not see them.  The
 * few declarations used here are all stable ABI.
 */

typedef __SIZE_TYPE__ size_t;
typedef long ssize_t;
typedef int pid_t;

#define NULL ((void *)0)
#define ENOSYS 38
#define AT_FDCWD (-100)
#define AT_SYMLINK_NOFOLLOW 0x100
#define AT_REMOVEDIR 0x200
#define AT_EMPTY_PATH 0x1000
#define O_TRUNC 01000
#define SIGSYS 31
#define SYS_SECCOMP 1
#define SA_SIGINFO 4
#define SA_RESTART 0x10000000
#define O_WRONLY 1
#define O_CREAT 0100
#define O_APPEND 02000

extern char **environ;
extern void *malloc(size_t);
extern void *dlsym(void *handle, const char *symbol);
extern char *getenv(const char *);
extern int open(const char *, int, ...);
extern ssize_t write(int, const void *, size_t);
extern int close(int);
extern int strcmp(const char *, const char *);
extern int strncmp(const char *, const char *, size_t);
extern size_t strlen(const char *);
extern char *strrchr(const char *, int);
extern void _exit(int) __attribute__((noreturn));

typedef struct { unsigned long __val[16]; } glibc_sigset_t;
typedef struct {
    void *handler;
    glibc_sigset_t mask;
    int flags;
    void (*restorer)(void);
} glibc_sigaction_t;
typedef int (*sigaction_fn)(int, const glibc_sigaction_t *,
                            glibc_sigaction_t *);

#define RTLD_NEXT ((void *)-1L)

#define BROKER_FLAG "--terminal-command-broker"
#define ENV_LOADER "FREEBUFF_NATIVE_LOADER"
#define ENV_LIBDIR "FREEBUFF_NATIVE_LIBDIR"
#define ENV_BINARY "FREEBUFF_NATIVE_BINARY"
#define ENV_LOG "FREEBUFF_SHIM_LOG"
#define ENV_TRACE "FREEBUFF_SHIM_TRACE"

typedef int (*execve_fn)(const char *, char *const[], char *const[]);
typedef int (*posix_spawn_fn)(pid_t *, const char *, const void *,
                              const void *, char *const[], char *const[]);

static void shim_log(const char *what, const char *detail);

typedef struct {
    void *ss_sp;
    int ss_flags;
    unsigned long ss_size;
} shim_stack_t;

#if defined(__x86_64__)
/* glibc ucontext_t: uc_flags, uc_link, uc_stack, then gregs[23]. */
typedef struct {
    unsigned long uc_flags;
    void *uc_link;
    shim_stack_t uc_stack;
    unsigned long gregs[23];
} shim_ucontext_t;
#define SHIM_RETURN_REG gregs[13] /* REG_RAX */
#elif defined(__aarch64__)
/* glibc ucontext_t: uc_flags, uc_link, uc_stack, uc_sigmask, then
 * mcontext_t.  mcontext_t is 16-byte aligned because its 4096-byte reserved
 * array is, so the kernel inserts 8 bytes after the 128-byte sigmask.  Without
 * that pad the ENOSYS write lands on fault_address and x0 keeps the syscall's
 * first argument. */
typedef struct {
    unsigned long uc_flags;
    void *uc_link;
    shim_stack_t uc_stack;
    unsigned long sigmask[16];
    unsigned long mcontext_pad;
    unsigned long fault_address;
    unsigned long regs[31];
} shim_ucontext_t;
#define SHIM_RETURN_REG regs[0]
#else
#error unsupported architecture for the spawn shim
#endif

/* The return slot must sit exactly where sigreturn reads it. */
#if defined(__x86_64__)
_Static_assert(__builtin_offsetof(shim_ucontext_t, gregs[13]) == 144,
               "x86_64 ucontext frame moved: REG_RAX is not at gregs[13]");
#elif defined(__aarch64__)
_Static_assert(__builtin_offsetof(shim_ucontext_t, regs[0]) == 184,
               "aarch64 ucontext frame moved: x0 is not at offset 184");
#endif

#if defined(__x86_64__)
/* x86_64 ucontext gregs order (sys/ucontext.h). */
#define SHIM_RDI 8
#define SHIM_RSI 9
#define SHIM_RDX 12
#define SHIM_RAX 13
#define SHIM_R10 2
#define SHIM_R8  0
#define SHIM_RIP 16

/*
 * Android's x86_64 app seccomp policy blocks the legacy path syscalls glibc and
 * Bun still issue (access, mkdir, stat, ...), while the *at variants are
 * allowed.  Rewrite the trapped syscall in place: the signal frame resumes at
 * the two-byte syscall instruction, so the kernel re-executes it with the new
 * number.  The -ENOSYS fallback stays for calls with no simple *at equivalent.
 */
static int shim_translate(shim_ucontext_t *uc, int nr)
{
    unsigned long *g = uc->gregs;
    unsigned long a0 = g[SHIM_RDI], a1 = g[SHIM_RSI], a2 = g[SHIM_RDX];

    switch (nr) {
    case 21: /* access(path, mode) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = a1;
        g[SHIM_RAX] = 269; /* faccessat */
        break;
    case 83: /* mkdir(path, mode) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = a1;
        g[SHIM_RAX] = 258; /* mkdirat */
        break;
    case 87: /* unlink(path) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = 0;
        g[SHIM_RAX] = 263; /* unlinkat */
        break;
    case 84: /* rmdir(path) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = AT_REMOVEDIR;
        g[SHIM_RAX] = 263; /* unlinkat */
        break;
    case 82: /* rename(old, new) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = (unsigned long)AT_FDCWD;
        g[SHIM_R10] = a1;
        g[SHIM_RAX] = 264; /* renameat */
        break;
    case 90: /* chmod(path, mode) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = a1;
        g[SHIM_R10] = 0;
        g[SHIM_RAX] = 268; /* fchmodat */
        break;
    case 92: /* chown(path, uid, gid) */
    case 94: /* lchown(path, uid, gid) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = a1;
        g[SHIM_R10] = a2;
        g[SHIM_R8] = nr == 94 ? AT_SYMLINK_NOFOLLOW : 0;
        g[SHIM_RAX] = 260; /* fchownat */
        break;
    case 4:  /* stat(path, buf) */
    case 6:  /* lstat(path, buf) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = a1;
        g[SHIM_R10] = nr == 6 ? AT_SYMLINK_NOFOLLOW : 0;
        g[SHIM_RAX] = 262; /* newfstatat */
        break;
    case 5:  /* fstat(fd, buf) */
        g[SHIM_RSI] = (unsigned long)"";
        g[SHIM_RDX] = a1;
        g[SHIM_R10] = AT_EMPTY_PATH;
        g[SHIM_RAX] = 262; /* newfstatat */
        break;
    case 2:  /* open(path, flags, mode) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = a1;
        g[SHIM_R10] = a2;
        g[SHIM_RAX] = 257; /* openat */
        break;
    case 85: /* creat(path, mode) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = O_WRONLY | O_CREAT | O_TRUNC;
        g[SHIM_R10] = a1;
        g[SHIM_RAX] = 257; /* openat */
        break;
    case 86: /* link(old, new) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = (unsigned long)AT_FDCWD;
        g[SHIM_R10] = a1;
        g[SHIM_R8] = 0;
        g[SHIM_RAX] = 265; /* linkat */
        break;
    case 88: /* symlink(target, linkpath) */
        g[SHIM_RDI] = a0;
        g[SHIM_RSI] = (unsigned long)AT_FDCWD;
        g[SHIM_RDX] = a1;
        g[SHIM_RAX] = 266; /* symlinkat */
        break;
    case 89: /* readlink(path, buf, size) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = a1;
        g[SHIM_R10] = a2;
        g[SHIM_RAX] = 267; /* readlinkat */
        break;
    case 133: /* mknod(path, mode, dev) */
        g[SHIM_RDI] = (unsigned long)AT_FDCWD;
        g[SHIM_RSI] = a0;
        g[SHIM_RDX] = a1;
        g[SHIM_R10] = a2;
        g[SHIM_RAX] = 259; /* mknodat */
        break;
    default:
        return 0;
    }
    g[SHIM_RIP] -= 2; /* re-execute the two-byte syscall instruction */
    return 1;
}
#else
static int shim_translate(shim_ucontext_t *uc, int nr)
{
    (void)uc;
    (void)nr;
    return 0;
}
#endif

/*
 * SECCOMP_RET_TRAP delivers SIGSYS with SYS_SECCOMP and the instruction
 * pointer at the syscall.  Translate a legacy path call to its *at variant, or
 * put -ENOSYS in the return register; the kernel resumes the caller with the
 * fallback errno.  Any other SIGSYS is not ours, so keep the default fatal
 * behaviour.
 */
static void shim_sigsys(int signo, void *info, void *context)
{
    int code = info ? *(int *)((char *)info + 8) : -1;
    int nr = info ? *(int *)((char *)info + 24) : -1;
    if (signo == SIGSYS && code == SYS_SECCOMP && context) {
        if (shim_translate((shim_ucontext_t *)context, nr)) {
            shim_log("sigsys", "seccomp -> *at translation");
            return;
        }
        shim_log("sigsys", "seccomp -> ENOSYS");
        ((shim_ucontext_t *)context)->SHIM_RETURN_REG =
            (unsigned long)-ENOSYS;
        return;
    }
    shim_log("sigsys", "unhandled");
    _exit(128 + SIGSYS);
}

static sigaction_fn real_sigaction;

static int shim_install_sigsys(void)
{
    glibc_sigaction_t sa;
    unsigned char *p = (unsigned char *)&sa;
    size_t i;

    if (!real_sigaction)
        real_sigaction = (sigaction_fn)dlsym(RTLD_NEXT, "sigaction");
    if (!real_sigaction) return -1;

    for (i = 0; i < sizeof(sa); i++) p[i] = 0;
    sa.handler = (void *)shim_sigsys;
    sa.flags = SA_SIGINFO | SA_RESTART;
    return real_sigaction(SIGSYS, &sa, NULL);
}

/*
 * Bun 1.3.x registers a SA_RESETHAND SIGSYS handler while bun.spawnSync runs.
 * That handler does not write -ENOSYS, and the reset turns the next trap into
 * a fatal SIGSYS.  Keep our seccomp handler installed across those calls; the
 * program's other signal handlers are untouched.
 */
int sigaction(int signum, const glibc_sigaction_t *act,
              glibc_sigaction_t *oldact)
{
    if (!real_sigaction)
        real_sigaction = (sigaction_fn)dlsym(RTLD_NEXT, "sigaction");
    if (!real_sigaction) return -1;
    if (signum == SIGSYS && act) {
        shim_log("sigaction", "SIGSYS replaced with the seccomp handler");
        return shim_install_sigsys();
    }
    return real_sigaction(signum, act, oldact);
}

__attribute__((constructor)) static void shim_install_sigsys_at_startup(void)
{
    shim_log("loaded", "the spawn/SIGSYS shim constructor ran");
    (void)shim_install_sigsys();
}

static void shim_log(const char *what, const char *detail)
{
    const char *path = getenv(ENV_LOG);
    char line[512];
    size_t n;
    int fd;

    if (!path || !*path) return;

    n = 0;
    line[n++] = '[';
    while (*what && n < sizeof(line) - 4) line[n++] = *what++;
    line[n++] = ']';
    line[n++] = ' ';
    if (detail) {
        while (*detail && n < sizeof(line) - 2) line[n++] = *detail++;
    }
    line[n++] = '\n';

    fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (fd < 0) return;
    (void)write(fd, line, n);
    close(fd);
}

static int has_broker_flag(char *const argv[])
{
    size_t i;

    if (!argv) return 0;
    for (i = 1; argv[i]; i++) {
        if (strcmp(argv[i], BROKER_FLAG) == 0) return 1;
    }
    return 0;
}

static int is_loader(const char *path, const char *loader)
{
    const char *base;

    if (!path) return 0;
    if (loader && *loader && strcmp(path, loader) == 0) return 1;

    base = strrchr(path, '/');
    base = base ? base + 1 : path;
    if (strncmp(base, "ld-linux", 8) == 0) return 1;
    if (strcmp(base, "ld.so") == 0) return 1;
    return 0;
}

/* Copy envp without LD_PRELOAD, which cannot be loaded by bionic children. */
static char **clean_env(char *const envp[])
{
    char *const *src = envp ? envp : environ;
    size_t count = 0;
    size_t i;
    size_t out = 0;
    char **copy;

    if (!src) return NULL;
    while (src[count]) count++;

    copy = (char **)malloc((count + 1) * sizeof(char *));
    if (!copy) return (char **)src;

    for (i = 0; i < count; i++) {
        if (strncmp(src[i], "LD_PRELOAD=", 11) == 0) continue;
        copy[out++] = src[i];
    }
    copy[out] = NULL;
    return copy;
}

/*
 * Build the loader invocation that actually runs the broker.  Returns NULL when
 * this exec must be left alone.
 */
static char **rewrite_argv(const char *path, char *const argv[],
                           const char *libdir, const char *binary)
{
    size_t argc = 0;
    size_t i;
    char **out;

    if (!libdir || !*libdir || !binary || !*binary) return NULL;
    if (!argv || !argv[0] || !has_broker_flag(argv)) return NULL;

    while (argv[argc]) argc++;

    /* path, --library-path, libdir, binary, original args (incl. NULL) */
    out = (char **)malloc((argc + 4) * sizeof(char *));
    if (!out) return NULL;

    out[0] = (char *)path;
    out[1] = (char *)"--library-path";
    out[2] = (char *)libdir;
    out[3] = (char *)binary;
    for (i = 1; i <= argc; i++) out[i + 3] = argv[i];
    return out;
}

int execve(const char *path, char *const argv[], char *const envp[])
{
    static execve_fn real;
    char **nenv;
    char **nargv = NULL;
    int broker = 0;

    if (!real) real = (execve_fn)dlsym(RTLD_NEXT, "execve");
    if (!real) return -1;

    nenv = clean_env(envp);
    if (getenv(ENV_TRACE)) shim_log("exec", path);

    if (is_loader(path, getenv(ENV_LOADER)) && has_broker_flag(argv)) {
        broker = 1;
        nargv = rewrite_argv(path, argv, getenv(ENV_LIBDIR),
                             getenv(ENV_BINARY));
    }

    if (nargv) {
        shim_log("spawn-shim", "rewrote broker exec through the loader");
        return real(path, nargv, nenv);
    }
    if (broker)
        shim_log("spawn-shim", "broker exec left broken: missing config");
    return real(path, argv, nenv);
}

int posix_spawn(pid_t *pid, const char *path, const void *file_actions,
                const void *attrp, char *const argv[], char *const envp[])
{
    static posix_spawn_fn real;
    char **nenv;

    if (!real) real = (posix_spawn_fn)dlsym(RTLD_NEXT, "posix_spawn");
    if (!real) return ENOSYS;

    nenv = clean_env(envp);

    if (is_loader(path, getenv(ENV_LOADER)) && has_broker_flag(argv)) {
        char **nargv = rewrite_argv(path, argv, getenv(ENV_LIBDIR),
                                    getenv(ENV_BINARY));
        if (nargv) {
            shim_log("spawn-shim", "rewrote broker posix_spawn through the loader");
            return real(pid, path, file_actions, attrp, nargv, nenv);
        }
    }
    return real(pid, path, file_actions, attrp, argv, nenv);
}

int posix_spawnp(pid_t *pid, const char *file, const void *file_actions,
                 const void *attrp, char *const argv[], char *const envp[])
{
    static posix_spawn_fn real;
    char **nenv;

    if (!real) real = (posix_spawn_fn)dlsym(RTLD_NEXT, "posix_spawnp");
    if (!real) return ENOSYS;

    nenv = clean_env(envp);

    if (is_loader(file, getenv(ENV_LOADER)) && has_broker_flag(argv)) {
        char **nargv = rewrite_argv(file, argv, getenv(ENV_LIBDIR),
                                    getenv(ENV_BINARY));
        if (nargv) return real(pid, file, file_actions, attrp, nargv, nenv);
    }
    return real(pid, file, file_actions, attrp, argv, nenv);
}
