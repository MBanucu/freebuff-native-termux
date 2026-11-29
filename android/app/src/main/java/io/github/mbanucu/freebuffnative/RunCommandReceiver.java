package io.github.mbanucu.freebuffnative;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

import java.lang.ref.WeakReference;

import io.github.mbanucu.termux.TermuxResult;
import io.github.mbanucu.termux.TermuxResultDispatcher;

/**
 * Receives the result bundle Termux sends back for a RUN_COMMAND.
 *
 * <p>Termux fills the one-shot {@code PendingIntent} created by
 * {@link io.github.mbanucu.termux.TermuxCommand}; the library parses the
 * bundle, and this receiver only formats it for the UI.
 *
 * <p>Declared in the manifest as not exported: only a PendingIntent created by
 * this app (and filled in by Termux) can deliver here.
 */
public final class RunCommandReceiver extends BroadcastReceiver {

    private static final String NO_RESULT =
            "Termux returned no result. Visible commands run in the Termux window; "
                    + "only background commands report back here.";

    interface Listener {
        void onCommandResult(String text);
    }

    private static WeakReference<Listener> listener;
    private static String pending;

    static void setListener(Listener next) {
        listener = next == null ? null : new WeakReference<>(next);
        if (next == null || pending == null) {
            return;
        }
        String text = pending;
        pending = null;
        next.onCommandResult(text);
    }

    @Override
    public void onReceive(Context context, Intent intent) {
        TermuxResult result = TermuxResultDispatcher.parse(intent);
        String text = result == null ? NO_RESULT : describe(result);
        Listener target = listener == null ? null : listener.get();
        if (target == null) {
            // The activity is not visible; hand it over on the next resume.
            pending = text;
        } else {
            pending = null;
            target.onCommandResult(text);
        }
    }

    private static String describe(TermuxResult result) {
        StringBuilder text = new StringBuilder();
        if (!result.errmsg.isEmpty()) {
            text.append(result.errmsg.trim()).append("\n\n");
        }
        if (!result.stdout.isEmpty()) {
            text.append(result.stdout.trim()).append('\n');
        }
        if (!result.stderr.isEmpty()) {
            text.append(result.stderr.trim()).append('\n');
        }
        if (text.length() == 0) {
            text.append("(no output)");
        }
        text.append("\nexit code ").append(result.exitCode == null ? -1 : result.exitCode);
        return text.toString();
    }
}
