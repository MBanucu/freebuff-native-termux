package io.github.mbanucu.freebuffnative;

import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertTrue;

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
import java.util.regex.Pattern;

/**
 * Drives the app on a device through accessibility, not through screenshots.
 *
 * <p>UI Automator subscribes to accessibility events, so every wait here
 * resolves the moment the UI changes; there is nothing to poll and no sleep.
 * The Termux side is real: the check goes out as a RUN_COMMAND and its result
 * has to come back before the assertion passes.
 *
 * <p>Runs with {@code adb shell am instrument}; see test/android-e2e.py.
 */
@RunWith(AndroidJUnit4.class)
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
public final class SetupFlowTest {

    private static final String PACKAGE = "io.github.mbanucu.freebuffnative";
    private static final String PERMISSION = "com.termux.permission.RUN_COMMAND";
    private static final long SHORT = 10_000;
    private static final long LONG = 120_000;

    private UiDevice device;

    @Rule
    public final ScreenstreamRule screenstream = new ScreenstreamRule();

    @Before
    public void openApp() throws Exception {
        device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation());
        device.executeShellCommand("pm grant " + PACKAGE + " " + PERMISSION);
        device.executeShellCommand("am start -W -n " + PACKAGE + "/.MainActivity");
        assertTrue("the app starts and sees Termux",
                device.wait(Until.hasObject(By.text("Termux is installed.")), 20_000));
        // The app is on screen, so the frame at this mark shows the state the
        // test starts from.  The host maps the test name to this device_ns.
        screenstream.markTest();
    }

    @Test
    public void aMainScreenOffersTheThreeActions() throws Exception {
        assertNotNull("setup", device.findObject(By.text("Set up freebuff-native")));
        assertNotNull("check", device.findObject(By.text("Check setup")));
        assertNotNull("open Termux", device.findObject(By.text("Open Termux")));
        shot("01-main.png");
    }

    @Test
    public void bConsentDialogStatesTheDownload() throws Exception {
        device.findObject(By.text("Set up freebuff-native")).click();
        assertTrue("the dialog appears",
                device.wait(Until.hasObject(By.text("Download about 540 MB?")), SHORT));
        UiObject2 message = device.wait(
                Until.findObject(By.textContains("freebuff-native --download")), SHORT);
        assertNotNull("the dialog shows the command it will run", message);
        String text = message.getText();
        assertTrue("the sizes are in the dialog", text.contains("136 MB") && text.contains("400 MB"));
        assertTrue("the source is named", text.contains("install.sh"));
        shot("02-consent.png");

        // This dialog is this app's own window, so it is in the accessibility
        // tree UiAutomator already owns; only the system permission dialog is
        // dispatched through screenstream's ui_sequence.
        device.findObject(By.text("CANCEL")).click();
        assertTrue("cancel closes the dialog",
                device.wait(Until.gone(By.text("Download about 540 MB?")), SHORT));
    }

    @Test
    public void cCheckReportsThroughTermux() throws Exception {
        device.findObject(By.text("Check setup")).click();
        UiObject2 line = device.wait(
                Until.findObject(By.textContains("native install complete")), LONG);
        assertNotNull("Termux returns the check output", line);
        assertTrue("the last line is a row in the accessibility tree",
                device.wait(Until.hasObject(By.textContains("exit code 0")), SHORT));
        // The old TextView exposed the whole result as one node.  Keep the same
        // assertions against the pane's screenText() and require the row nodes
        // as well, so the text contract did not get weaker with the swap.
        String report = TerminalPane.screenText();
        assertNotNull("the pane is in the resumed activity", report);
        assertTrue("the check exited 0", report.contains("exit code 0"));
        assertTrue("the report names the shim", report.contains("spawn shim present"));
        assertTrue("the output is more than one accessibility row",
                TerminalPane.rowCount() > 1);
        String rows = TerminalPane.accessibilityText();
        assertNotNull("the rows are readable", rows);
        assertTrue("the rows carry the check output", rows.contains("native install complete"));
        assertTrue("the read-only pane publishes no editable node",
                !TerminalPane.hasEditableNode());
        assertTrue("the background check stays in the app",
                device.hasObject(By.pkg(PACKAGE)));
        shot("03-check.png");
    }

    private void shot(String name) throws Exception {
        File dir = new File(InstrumentationRegistry.getInstrumentation()
                .getTargetContext().getExternalFilesDir(null), "screenshots");
        assertTrue("screenshot directory", dir.isDirectory() || dir.mkdirs());
        assertTrue("screenshot " + name, device.takeScreenshot(new File(dir, name)));
    }
}
