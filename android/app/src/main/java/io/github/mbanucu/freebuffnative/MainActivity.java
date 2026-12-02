package io.github.mbanucu.freebuffnative;

import io.github.mbanucu.termux.setup.SetupActivity;
import io.github.mbanucu.termux.setup.SetupAgent;

/**
 * The launcher activity.
 *
 * <p>The shared setup framework owns the navigation shell with its Overview,
 * Setup, Tools, Help and About destinations, the About/version block, the
 * contextual help, and the consent, run, result and uninstall screens, the
 * Termux preflight and the RUN_COMMAND transport. This app only supplies its
 * branding (label, icon and theme) and the Freebuff recipe in
 * {@link FreebuffAgent}.
 */
public final class MainActivity extends SetupActivity {

    @Override
    protected SetupAgent agent() {
        return new FreebuffAgent();
    }
}
