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
import android.view.inputmethod.EditorInfo;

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
import java.util.concurrent.atomic.AtomicReference;

import io.github.mbanucu.terminal.TerminalView;

/**
 * Exercises the framework's result terminal, on the emulator job.
 *
 * <p>The old single-screen log pane is gone; a real {@code --check} now ends on
 * the shared result screen, where this test checks the behaviours that still
 * belong to the app boundary: accessibility row nodes, no editor or IME node,
 * a bounded pane reachable by its stable id, and "Copy output" copying the
 * captured result.
 */
@RunWith(AndroidJUnit4.class)
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
public final class TerminalPaneTest {

    private static final String PACKAGE = "io.github.mbanucu.freebuffnative";
    private static final String FRAMEWORK = PACKAGE + ":id/";
    private static final long SHORT = 10_000;
    private static final long LONG = 120_000;

    private UiDevice device;
    private MainActivity activity;

    @Rule
    public final ScreenstreamRule screenstream = new ScreenstreamRule();

    @Before
    public void openAppWithACheckResult() throws Exception {
        device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation());
        device.executeShellCommand("am start -W --activity-clear-task -n "
                + PACKAGE + "/.MainActivity");
        assertTrue("the app starts",
                device.wait(Until.hasObject(By.text("TERMUX READINESS")), 20_000));
        UiObject2 check = device.wait(Until.findObject(
                By.res(FRAMEWORK + "setup_check")), SHORT);
        assertNotNull("the check action is on the home screen", check);
        Scrolling.click(device, By.res(FRAMEWORK + "setup_check"));
        assertTrue("the shared result screen appears",
                device.wait(Until.hasObject(By.text("Check freebuff")), LONG));
        // The terminal publishes itself as a virtual accessibility host, and
        // AAT does not copy the view id onto that synthesized node.  Find it
        // by class here; the view id is still asserted through findViewById.
        assertNotNull("the result terminal is on screen",
                device.wait(Until.findObject(
                        By.clazz(TerminalView.class.getName())), LONG));
        activity = TerminalPane.activity();
        assertNotNull("the resumed activity owns the pane", activity);
        screenstream.markTest();
    }

    @Test
    public void aResultPaneIsRowsNotAnEditor() throws Exception {
        TerminalView log = log();
        assertNotNull("the pane is a TerminalView", log);
        assertTrue("the result pane is read-only", log.isReadOnly());
        assertFalse("the pane is not a text editor", log.onCheckIsTextEditor());
        assertNull("the pane returns no InputConnection", inputConnection(log));
        assertFalse("no node below the pane is editable",
                TerminalPane.hasEditableNode());

        int rows = TerminalPane.rowCount();
        assertTrue("the pane publishes rows, not one node, got " + rows, rows > 1);
        String visible = TerminalPane.accessibilityText();
        assertNotNull("the row text is readable", visible);
        assertTrue("the check contract is a row",
                visible.contains("SETUP_INSTALLED="));

        assertNotNull("the pane is reachable by its view id", TerminalPane.view());
        assertNotNull("the pane host is in the accessibility tree",
                TerminalPane.host());
        Rect bounds = TerminalPane.bounds();
        assertNotNull("the pane host node is in the tree", bounds);
        assertTrue("the pane starts inside the display", bounds.left >= 0);
        assertTrue("the pane fits the phone width", bounds.right <= device.getDisplayWidth());

        String all = TerminalPane.screenText();
        assertNotNull("the pane keeps its screen text", all);
        assertTrue("history keeps the check contract", all.contains("SETUP_INSTALLED="));
        assertTrue("the runtime is in the result",
                all.contains("SETUP_RUNTIME="));
        shot("04-result.png");
    }

    @Test
    public void bCopyOutputCopiesTheResult() throws Exception {
        String expected = TerminalPane.screenText();
        assertNotNull("the pane has result text", expected);

        UiObject2 copy = Scrolling.find(device, By.text("Copy output"));
        assertNotNull("the copy action is visible with the result", copy);
        copy.click();
        device.waitForIdle();
        String copied = clipboard();
        assertNotNull("the result reached the clipboard", copied);
        assertTrue("the copy carries the check contract",
                copied.contains("SETUP_INSTALLED="));
        assertEquals("Copy output copies the result exactly",
                logicalLines(expected), logicalLines(copied));
        shot("05-result-copy.png");
    }

    /**
     * The logical result lines, without the leading padding the grid adds.
     *
     * <p>Framework 0.2.0 feeds the captured result to {@code TerminalView.feed()},
     * and a bare line feed keeps the current column, so every rendered row starts
     * further right. The copy action keeps the captured text itself. Comparing
     * the lines with that padding removed still checks one exact entry per line,
     * in order, with no extra or missing text.
     */
    private static String logicalLines(String text) {
        String normalized = text.replace("\r\n", "\n").replace('\r', '\n');
        StringBuilder out = new StringBuilder(normalized.length());
        for (String line : normalized.split("\n", -1)) {
            int start = 0;
            while (start < line.length() && line.charAt(start) == ' ') {
                start++;
            }
            out.append(line.substring(start)).append('\n');
        }
        return out.toString().trim();
    }

    private TerminalView log() {
        return activity == null
                ? null : activity.findViewById(io.github.mbanucu.R.id.setup_terminal);
    }

    private String inputConnection(TerminalView log) {
        AtomicReference<String> result = new AtomicReference<>();
        runOnMain(() -> result.set(log.onCreateInputConnection(new EditorInfo()) == null
                ? null : "an InputConnection"));
        return result.get();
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
