package io.github.mbanucu.freebuffnative;

import java.util.Arrays;
import java.util.Collections;
import java.util.EnumSet;
import java.util.List;
import java.util.Set;

import io.github.mbanucu.termux.setup.Capability;
import io.github.mbanucu.termux.setup.Consent;
import io.github.mbanucu.termux.setup.SetupAgent;
import io.github.mbanucu.termux.setup.UninstallOption;

/**
 * The Freebuff recipe for the shared setup framework.
 *
 * <p>It describes only the product-specific facts: the commands the app sends
 * to Termux, the disclosure shown before them, the supported uninstall choices
 * and the capabilities the shared flow may expose. The framework owns the
 * screens and the Termux transport.
 */
public final class FreebuffAgent implements SetupAgent {

    /** Where the installer and the signed APT repository are published. */
    private static final String REPOSITORY = "https://mbanucu.github.io/freebuff-native-termux";

    static final String INSTALL_COMMAND =
            "curl -fsSL " + REPOSITORY + "/install.sh | bash"
                    + " && pkg install -y freebuff-native"
                    + " && freebuff-native --download";
    static final String CHECK_BASE = "freebuff-native --check";
    static final String OPEN_COMMAND = "freebuff";

    /**
     * A read-only status probe in the framework's line format.
     *
     * <p>It reuses the installer's own {@code --check} for the glibc/shim
     * closure, runs the wrapper with a timeout so a truncated binary cannot
     * hang the check, and prints only a sanitized version plus fixed messages.
     * The installer's output is discarded, so no path, token or credential can
     * reach the status card.
     *
     * <p>Transport safety: the framework sends this string as one argv element
     * after {@code bash -lc}, so Termux does not quote, re-split or wrap it
     * again. The quoting below is exactly what the inner bash sees; the snippet
     * sticks to POSIX sh syntax so it also works under {@code sh}.
     */
    static final String CHECK_COMMAND =
            "pkg=missing; "
            + "if command -v dpkg-query >/dev/null 2>&1; then "
            + "if dpkg-query -W -f='${Status}' freebuff-native 2>/dev/null "
            + "| grep -q 'install ok installed'; then pkg=installed; fi; "
            + "else "
            + "if command -v freebuff-native >/dev/null 2>&1; then pkg=installed; fi; "
            + "fi; "
            + "runtime=missing; error=; "
            + "if ! command -v freebuff-native >/dev/null 2>&1; then "
            + "error='freebuff-native launcher is missing; run pkg install freebuff-native'; "
            + "elif " + CHECK_BASE + " >/dev/null 2>&1; then "
            + "runtime=glibc+shim; "
            + "else "
            + "runtime=incomplete; "
            + "error='freebuff-native --check reports an incomplete install; "
            + "run freebuff-native --download to repair'; "
            + "fi; "
            + "installed=false; version=; "
            + "if [ \"$runtime\" = glibc+shim ]; then "
            + "if out=$(timeout 20 freebuff --version </dev/null 2>&1); then rc=0; "
            + "else rc=$?; fi; "
            + "candidate=$(printf '%s\\n' \"$out\" "
            + "| grep -o '[0-9][0-9]*\\.[0-9][0-9]*[0-9A-Za-z.+-]*' | head -n 1) "
            + "|| candidate=; "
            + "if [ \"$rc\" -eq 0 ] && [ -n \"$candidate\" ]; then "
            + "installed=true; version=$candidate; error=; "
            + "else "
            + "error='freebuff --version failed (exit '\"$rc\"'); "
            + "run freebuff doctor'; "
            + "fi; "
            + "fi; "
            + "printf 'SETUP_INSTALLED=%s\\n' \"$installed\"; "
            + "if [ -n \"$version\" ]; then printf 'SETUP_VERSION=%s\\n' \"$version\"; fi; "
            + "printf 'SETUP_PACKAGE=%s\\n' \"$pkg\"; "
            + "printf 'SETUP_RUNTIME=%s\\n' \"$runtime\"; "
            + "if [ -n \"$error\" ]; then printf 'SETUP_ERROR=%s\\n' \"$error\"; fi; "
            + "exit 0";

    // The framework's consent screen has no free-form body, so the facts that
    // used to be a paragraph live in the source bullets. It still shows the
    // title, the total download and the exact command.
    private static final Consent CONSENT = Consent.of(
            "Download about 540 MB?",
            "about 540 MB",
            Arrays.asList(
                    "Installer: " + REPOSITORY + "/install.sh",
                    "APT repository: " + REPOSITORY + "/ "
                            + "(signed freebuff-native package, about 30 KB)",
                    "glibc runtime: https://packages-cf.termux.dev/apt/termux-glibc "
                            + "(about 400 MB installed)",
                    "Freebuff release: "
                            + "https://github.com/CodebuffAI/codebuff-community/releases "
                            + "(about 136 MB, verified against its published sha256)",
                    "The prebuilt spawn shim is included in the package; "
                            + "no extra download."),
            INSTALL_COMMAND);

    // Both options map to the package's maintainer script: remove deletes the
    // launcher, the managed freebuff binary and the spawn shim; purge also
    // deletes the downloaded binary and parser data. Credentials, settings and
    // projects are never touched.
    private static final List<UninstallOption> UNINSTALL_OPTIONS =
            Collections.unmodifiableList(Arrays.asList(
                    UninstallOption.of(
                            "uninstall",
                            "Uninstall freebuff-native",
                            "Remove freebuff-native, its launcher and spawn shim; the APT "
                                    + "source and ~/.config/manicode stay.",
                            "dpkg -r freebuff-native"),
                    UninstallOption.destructive(
                            "purge",
                            "Purge freebuff-native",
                            "Also remove the freebuff binary and parser data; the APT "
                                    + "source, credentials and projects stay.",
                            "dpkg -P freebuff-native")));

    private static final Set<Capability> CAPABILITIES = Collections.unmodifiableSet(
            EnumSet.of(Capability.OPEN_AGENT, Capability.DIAGNOSTICS, Capability.PURGE));

    @Override
    public String id() {
        return "freebuff";
    }

    @Override
    public String displayName() {
        return "freebuff";
    }

    @Override
    public Consent consent() {
        return CONSENT;
    }

    @Override
    public String installCommand() {
        return INSTALL_COMMAND;
    }

    @Override
    public String checkCommand() {
        return CHECK_COMMAND;
    }

    @Override
    public String openCommand() {
        return OPEN_COMMAND;
    }

    @Override
    public List<UninstallOption> uninstallOptions() {
        return UNINSTALL_OPTIONS;
    }

    @Override
    public Set<Capability> capabilities() {
        return CAPABILITIES;
    }
}
