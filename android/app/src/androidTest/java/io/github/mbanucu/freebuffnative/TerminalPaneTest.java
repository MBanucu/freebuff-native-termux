package io.github.mbanucu.freebuffnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.graphics.Rect;
import android.os.SystemClock;
import android.view.View;
import android.view.ViewGroup;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.inputmethod.EditorInfo;
import android.widget.ScrollView;

import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import androidx.test.uiautomator.By;
import androidx.test.uiautomator.UiDevice;
import androidx.test.uiautomator.UiObject2;
import androidx.test.uiautomator.Until;

import org.junit.Before;
import org.junit.FixMethodOrder;
import org.junit.Rule;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.junit.runners.MethodSorters;

import java.io.File;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

import io.github.mbanucu.terminal.TerminalView;

/**
 * Exercises the read-only AAT log pane itself, on the emulator job.
 *
 * <p>A real {@code --check} is short; this test feeds the pane a long synthetic
 * result through the same {@code onCommandResult} path the Termux receiver
 * uses, then checks the behaviours the issue names: rows in the accessibility
 * tree, scrollback that holds the reader's place, exact copy-all and selection
 * copy, and no editor or IME node.
 */
@RunWith(AndroidJUnit4.class)
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
public final class TerminalPaneTest {

    private static final String PACKAGE = "io.github.mbanucu.freebuffnative";
    private static final long SHORT = 10_000;
    private static final int LINES = 300;

    private UiDevice device;
    private MainActivity activity;

    @Rule
    public final ScreenstreamRule screenstream = new ScreenstreamRule();

    @Before
    public void openAppWithALongLog() throws Exception {
        device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation());
        device.executeShellCommand("am start -W -n " + PACKAGE + "/.MainActivity");
        assertTrue("the app starts",
                device.wait(Until.hasObject(By.text("Check setup")), 20_000));
        activity = TerminalPane.activity();
        assertNotNull("the resumed activity owns the pane", activity);
        runOnMain(() -> log().scrollToBottom());

        StringBuilder text = new StringBuilder();
        for (int i = 0; i < LINES; i++) {
            text.append("long-output-").append(i)
                    .append(": the read-only pane keeps this line in scrollback")
                    .append('\n');
        }
        text.append("exit code 0");
        String longResult = text.toString();
        runOnMain(() -> activity.onCommandResult(longResult));
        // The page is taller than the display; bring the bounded pane and its
        // copy button fully on screen before the gesture tests use them.
        assertTrue("the page contains the log pane", showPane());

        assertTrue("the live end follows the long output",
                device.wait(Until.hasObject(By.textContains("long-output-" + (LINES - 1))),
                        SHORT));
        screenstream.markTest();
    }

    @Test
    public void aLongOutputIsRowsNotAnEditor() throws Exception {
        TerminalView log = log();
        assertNotNull("the pane is a TerminalView", log);
        assertTrue("the pane is read-only", log.isReadOnly());
        assertFalse("the pane is not a text editor", log.onCheckIsTextEditor());
        assertNull("the pane returns no InputConnection",
                inputConnection(log));
        assertFalse("no node below the pane is editable",
                TerminalPane.hasEditableNode());

        int rows = TerminalPane.rowCount();
        assertTrue("the pane publishes several rows, not one node, got " + rows,
                rows > 3);
        String visible = TerminalPane.accessibilityText();
        assertNotNull("the row text is readable", visible);
        assertTrue("the newest line is a row", visible.contains("long-output-299"));
        assertTrue("the exit status is a row", visible.contains("exit code 0"));

        assertNotNull("the pane host is reachable by its view id",
                TerminalPane.hostByViewId());
        Rect bounds = TerminalPane.bounds();
        assertNotNull("the pane host node is in the tree", bounds);
        assertTrue("the pane starts inside the display", bounds.left >= 0);
        assertTrue("the pane fits the phone width", bounds.right <= device.getDisplayWidth());

        String all = TerminalPane.screenText();
        assertNotNull("the pane keeps its screen text", all);
        assertTrue("history keeps the first line", all.contains("long-output-0:"));
        assertTrue("history keeps the exit status", all.contains("exit code 0"));
        shot("04-log.png");
    }

    @Test
    public void bScrollBackHoldsCopyAllAndSelectionCopy() throws Exception {
        Rect bounds = TerminalPane.bounds();
        assertNotNull("the pane host node is in the tree", bounds);

        // Drag down: the content moves down, so the reader moves to older rows.
        // (AAT adds a positive scroll for a downward finger delta.)
        device.swipe(bounds.centerX(), bounds.top + 20,
                bounds.centerX(), bounds.bottom - 20, 30);
        device.waitForIdle();
        int offset = settledScrollOffset();
        assertTrue("a drag scrolls back into history, offset " + offset, offset > 0);

        String visible = TerminalPane.accessibilityText();
        assertNotNull(visible);
        String[] rows = visible.split("\n");
        String anchor = rows[rows.length / 2];
        assertFalse("the anchor row is not blank", anchor.trim().isEmpty());

        // Appending while scrolled back must not yank the reader to the bottom.
        runOnMain(() -> activity.onCommandResult("while-scrolled output line"));
        device.waitForIdle();
        assertTrue("the reader is still above the live end", scrollOffset() > 0);
        assertFalse("following is paused while scrolled back", following());
        String after = TerminalPane.accessibilityText();
        assertTrue("the pane still publishes the row being read. anchor '"
                        + anchor.trim() + "', offset " + offset + " -> " + scrollOffset()
                        + ", before [" + edges(visible) + "], after [" + edges(after) + "]",
                after != null && after.contains(anchor.trim()));
        assertTrue("UiAutomator still finds the row being read",
                device.wait(Until.hasObject(By.textContains(anchor.trim())), SHORT));

        runOnMain(() -> log().scrollToBottom());
        assertEquals("scrollToBottom returns to the live end", 0, scrollOffset());
        assertTrue("scrollToBottom resumes following", following());
        assertTrue("the new line is at the live end",
                device.wait(Until.hasObject(By.textContains("while-scrolled output line")),
                        SHORT));

        String expected = TerminalPane.screenText();
        assertNotNull(expected);
        UiObject2 copy = device.findObject(By.text("Copy output"));
        assertNotNull("the copy-all action is visible with the pane", copy);
        copy.click();
        assertEquals("Copy output copies the whole pane exactly", expected, clipboard());

        // Selection copy is AAT's path: select the word at the cursor, then run
        // the host node's COPY action.
        runOnMain(() -> log().append("selection-target"));
        device.waitForIdle();
        assertTrue("select-word-at-cursor and COPY run on the host node",
                selectWordAtCursorAndCopy());
        String selected = clipboard();
        assertNotNull("the selection reached the clipboard", selected);
        assertEquals("selection copy is exactly AAT's selected text",
                selectedText(), selected);
        assertTrue("the selected line is the appended one: " + selected,
                selected.contains("selection-target"));

        shot("05-log-scroll.png");
    }

    /** The first and last row of a dump, for a failure message that fits. */
    private static String edges(String text) {
        if (text == null) {
            return "null";
        }
        String[] rows = text.split("\n");
        String first = "";
        String last = "";
        for (String row : rows) {
            if (!row.trim().isEmpty()) {
                if (first.isEmpty()) {
                    first = row;
                }
                last = row;
            }
        }
        return first + " ... " + last;
    }

    private TerminalView log() {
        return activity == null ? null : activity.findViewById(R.id.output_log);
    }

    private String inputConnection(TerminalView log) {
        AtomicReference<String> result = new AtomicReference<>();
        runOnMain(() -> result.set(log.onCreateInputConnection(new EditorInfo()) == null
                ? null : "an InputConnection"));
        return result.get();
    }

    private int scrollOffset() {
        AtomicInteger offset = new AtomicInteger(-1);
        runOnMain(() -> offset.set(log().scrollOffset()));
        return offset.get();
    }

    /**
     * The offset after the drag's fling has stopped moving.  A fling is a
     * sequence of frames, so the first non-zero reading is not the resting
     * place, and the row captured as the anchor must be the row still shown
     * when the next output arrives.
     */
    private int settledScrollOffset() {
        long deadline = SystemClock.uptimeMillis() + SHORT;
        int last = -1;
        int stable = 0;
        while (SystemClock.uptimeMillis() < deadline) {
            int current = scrollOffset();
            if (current == last) {
                stable++;
            } else {
                stable = 0;
                last = current;
            }
            if (stable >= 2) {
                return current;
            }
            SystemClock.sleep(100);
        }
        return scrollOffset();
    }

    /** Scroll the page to its end so the bounded pane is fully on screen. */
    private boolean showPane() {
        AtomicReference<Boolean> found = new AtomicReference<>(false);
        runOnMain(() -> found.set(scrollPageToEnd(activity.getWindow().getDecorView())));
        device.waitForIdle();
        return found.get();
    }

    private static boolean scrollPageToEnd(View view) {
        if (view instanceof ScrollView) {
            ((ScrollView) view).fullScroll(View.FOCUS_DOWN);
            return true;
        }
        if (view instanceof ViewGroup) {
            ViewGroup group = (ViewGroup) view;
            for (int i = 0; i < group.getChildCount(); i++) {
                if (scrollPageToEnd(group.getChildAt(i))) {
                    return true;
                }
            }
        }
        return false;
    }

    private boolean following() {
        AtomicReference<Boolean> follows = new AtomicReference<>(false);
        runOnMain(() -> follows.set(log().isFollowingOutput()));
        return follows.get();
    }

    private String selectedText() {
        AtomicReference<String> value = new AtomicReference<>();
        runOnMain(() -> value.set(log().selectedText()));
        return value.get();
    }

    private String clipboard() {
        AtomicReference<String> value = new AtomicReference<>();
        runOnMain(() -> {
            ClipboardManager manager =
                    (ClipboardManager) activity.getSystemService(Context.CLIPBOARD_SERVICE);
            if (manager == null) {
                return;
            }
            ClipData clip = manager.getPrimaryClip();
            if (clip == null || clip.getItemCount() == 0) {
                return;
            }
            CharSequence text = clip.getItemAt(0).getText();
            value.set(text == null ? null : text.toString());
        });
        return value.get();
    }

    private boolean selectWordAtCursorAndCopy() {
        AccessibilityNodeInfo host = TerminalPane.host();
        if (host == null) {
            return false;
        }
        int select = -1;
        for (AccessibilityNodeInfo.AccessibilityAction action : host.getActionList()) {
            CharSequence label = action.getLabel();
            if (label != null && "Select word at cursor".contentEquals(label)) {
                select = action.getId();
                break;
            }
        }
        if (select < 0 || !host.performAction(select)) {
            return false;
        }
        AccessibilityNodeInfo selected = TerminalPane.host();
        return selected != null
                && selected.performAction(AccessibilityNodeInfo.ACTION_COPY);
    }

    private void runOnMain(Runnable action) {
        InstrumentationRegistry.getInstrumentation().runOnMainSync(action);
    }

    private void shot(String name) throws Exception {
        File dir = new File(InstrumentationRegistry.getInstrumentation()
                .getTargetContext().getExternalFilesDir(null), "screenshots");
        assertTrue("screenshot directory", dir.isDirectory() || dir.mkdirs());
        assertTrue("screenshot " + name, device.takeScreenshot(new File(dir, name)));
    }
}
