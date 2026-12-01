package io.github.mbanucu.freebuffnative;

import android.app.Activity;
import android.app.UiAutomation;
import android.graphics.Rect;
import android.os.Looper;
import android.view.accessibility.AccessibilityNodeInfo;

import androidx.test.platform.app.InstrumentationRegistry;
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry;
import androidx.test.runner.lifecycle.Stage;

import java.util.Collection;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;

import io.github.mbanucu.terminal.TerminalView;

/**
 * Reads the framework's result terminal from the instrumentation process.
 *
 * <p>The pane is not an {@code EditText} with one text value: AAT publishes one
 * accessibility node per visible row.  The full text still exists in the view,
 * and the tests use both: {@link #screenText()} feeds exact copy assertions,
 * while {@link #accessibilityText()} and {@link #rowCount()} prove the rows are
 * what a reader gets.
 */
final class TerminalPane {

    static final String PACKAGE = "io.github.mbanucu.freebuffnative";
    private static final String ID = "io.github.mbanucu:id/setup_terminal";
    private static final String TERMINAL_CLASS =
            "io.github.mbanucu.terminal.TerminalView";
    private static final int UI_AUTOMATION_FLAGS =
            UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES;

    private TerminalPane() {
    }

    /** The resumed app activity; must be called on the main thread. */
    static MainActivity activityOnMain() {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            throw new IllegalStateException("activityOnMain must run on the main thread");
        }
        Collection<Activity> resumed = ActivityLifecycleMonitorRegistry.getInstance()
                .getActivitiesInStage(Stage.RESUMED);
        for (Activity activity : resumed) {
            if (activity instanceof MainActivity) {
                return (MainActivity) activity;
            }
        }
        return null;
    }

    static MainActivity activity() {
        AtomicReference<MainActivity> found = new AtomicReference<>();
        InstrumentationRegistry.getInstrumentation().runOnMainSync(
                () -> found.set(activityOnMain()));
        return found.get();
    }

    static TerminalView view() {
        MainActivity activity = activity();
        return activity == null ? null : activity.findViewById(io.github.mbanucu.R.id.setup_terminal);
    }

    /** The pane's whole text, including history that scrolled off the grid. */
    static String screenText() {
        AtomicReference<String> text = new AtomicReference<>();
        InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> {
            MainActivity activity = activityOnMain();
            TerminalView view = activity == null
                    ? null : activity.findViewById(io.github.mbanucu.R.id.setup_terminal);
            if (view != null) {
                text.set(view.screenText());
            }
        });
        return text.get();
    }

    /** The host node found only through its view id, or null. */
    static AccessibilityNodeInfo hostByViewId() {
        AccessibilityNodeInfo root = InstrumentationRegistry.getInstrumentation()
                .getUiAutomation(UI_AUTOMATION_FLAGS).getRootInActiveWindow();
        if (root == null) {
            return null;
        }
        List<AccessibilityNodeInfo> matches =
                root.findAccessibilityNodeInfosByViewId(ID);
        return matches.isEmpty() ? null : matches.get(0);
    }

    /** The host accessibility node that owns the virtual row nodes. */
    static AccessibilityNodeInfo host() {
        AccessibilityNodeInfo host = hostByViewId();
        if (host != null) {
            return host;
        }
        AccessibilityNodeInfo root = InstrumentationRegistry.getInstrumentation()
                .getUiAutomation(UI_AUTOMATION_FLAGS).getRootInActiveWindow();
        return root == null ? null : findTerminal(root);
    }

    /**
     * The host node's bounds.  AAT 0.3.1 fills {@code viewIdResourceName}, so
     * the host is normally found by id; the class-name walk stays as a guard
     * for a node the framework has not refreshed yet.
     */
    static Rect bounds() {
        AccessibilityNodeInfo host = host();
        if (host == null) {
            return null;
        }
        Rect bounds = new Rect();
        host.getBoundsInScreen(bounds);
        return bounds;
    }

    private static AccessibilityNodeInfo findTerminal(AccessibilityNodeInfo node) {
        if (TERMINAL_CLASS.equals(String.valueOf(node.getClassName()))) {
            return node;
        }
        for (int i = 0; i < node.getChildCount(); i++) {
            AccessibilityNodeInfo child = node.getChild(i);
            if (child == null) {
                continue;
            }
            AccessibilityNodeInfo found = findTerminal(child);
            if (found != null) {
                return found;
            }
        }
        return null;
    }

    /** The visible rows joined with newlines, as accessibility publishes them. */
    static String accessibilityText() {
        AccessibilityNodeInfo host = host();
        if (host == null) {
            return null;
        }
        StringBuilder text = new StringBuilder();
        appendText(host, text, true);
        return text.toString();
    }

    private static void appendText(AccessibilityNodeInfo node, StringBuilder out,
            boolean isHost) {
        if (!isHost) {
            CharSequence text = node.getText();
            if (text != null && text.length() > 0) {
                out.append(text).append('\n');
            }
        }
        for (int i = 0; i < node.getChildCount(); i++) {
            AccessibilityNodeInfo child = node.getChild(i);
            if (child != null) {
                appendText(child, out, false);
            }
        }
    }

    /** How many rows the pane put in the accessibility tree. */
    static int rowCount() {
        AccessibilityNodeInfo host = host();
        return host == null ? -1 : host.getChildCount();
    }

    /** True when the pane (or anything below it) exposes an editable node. */
    static boolean hasEditableNode() {
        AccessibilityNodeInfo host = host();
        return host != null && editable(host, true);
    }

    private static boolean editable(AccessibilityNodeInfo node, boolean isHost) {
        CharSequence className = node.getClassName();
        if (!isHost && (node.isEditable()
                || (className != null
                        && "android.widget.EditText".contentEquals(className)))) {
            return true;
        }
        for (int i = 0; i < node.getChildCount(); i++) {
            AccessibilityNodeInfo child = node.getChild(i);
            if (child != null && editable(child, false)) {
                return true;
            }
        }
        return false;
    }
}
