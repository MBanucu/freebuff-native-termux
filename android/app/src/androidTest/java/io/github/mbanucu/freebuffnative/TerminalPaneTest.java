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
        assertTrue("the app starts on the Overview page",
                device.wait(Until.hasObject(By.res(FRAMEWORK + "setup_page_title")
                        .text("Overview")), 20_000));
        Navigation.open(device, "setup_menu_setup", "Setup");
        assertTrue("the check action is enabled on Setup",
                Navigation.waitForEnabled(device, FRAMEWORK + "setup_check", 20_000));
        Scrolling.click(device, By.res(FRAMEWORK + "setup_check"));
        assertTrue("the shared result screen appears",
                device.wait(Until.hasObject(By.text("Check freebuff")), LONG));
        // The terminal publishes itself as a virtual accessibility host, and
        // AAT does not copy the view id onto that synthesized node.  Find it
        // by class here; the view id is still asserted through findViewById.
        assertNotNull("the result terminal is on screen",
                device.wait(Until.findObject(
                        By.clazz(TerminalView.class.getName())), LONG));
        // The check writes its rows as virtual accessibility nodes after the
        // terminal view appears.  Wait for the contract row before the tests
        // read rowCount(), which otherwise races the node update: run
        // 46916876786 saw the finished screen but a zero-child host.
        assertTrue("the check result reaches the terminal",
                device.wait(Until.hasObject(
                        By.textContains("SETUP_INSTALLED=")), LONG));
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
                expected.trim(), copied.trim());
        shot("05-result-copy.png");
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
