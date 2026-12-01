package io.github.mbanucu.freebuffnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertTrue;

import android.os.SystemClock;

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

/**
 * Drives the shared setup screens on a device through accessibility, not
 * through screenshots.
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
    private static final String FRAMEWORK = "io.github.mbanucu:id/";
    private static final long SHORT = 10_000;
    private static final long LONG = 120_000;

    private UiDevice device;

    @Rule
    public final ScreenstreamRule screenstream = new ScreenstreamRule();

    @Before
    public void openApp() throws Exception {
        device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation());
        device.executeShellCommand("pm grant " + PACKAGE + " " + PERMISSION);
        device.executeShellCommand("am start -W --activity-clear-task -n "
                + PACKAGE + "/.MainActivity");
        assertTrue("the app starts and shows the Termux preflight",
                device.wait(Until.hasObject(By.text("TERMUX READINESS")), 20_000));
        assertTrue("the app is ready to run a command",
                waitForEnabled(FRAMEWORK + "setup_install", 20_000));
        // The app is on screen, so the frame at this mark shows the state the
        // test starts from.  The host maps the test name to this device_ns.
        screenstream.markTest();
    }

    @Test
    public void aHomeShowsPreflightStatusAndActions() throws Exception {
        assertNotNull("preflight card", device.findObject(By.text("TERMUX READINESS")));
        assertNotNull("the permission row is in the preflight",
                device.findObject(By.text("RUN_COMMAND permission")));
        assertNotNull("the preflight reports Termux ready",
                device.findObject(By.text("Ready")));
        assertNotNull("status card", device.findObject(By.text("AGENT STATUS")));
        assertNotNull("no check has run yet",
                device.findObject(By.text("Not checked yet.")));
        assertNotNull("install", device.findObject(By.text("Install freebuff")));
        assertNotNull("check", device.findObject(By.text("Check setup")));
        assertNotNull("uninstall", device.findObject(By.text("Uninstall")));
        assertNotNull("open", device.findObject(By.text("Open freebuff")));
        shot("01-main.png");
    }

    @Test
    public void bConsentShowsTheDownloadSourcesAndCommand() throws Exception {
        Scrolling.click(device, By.res(FRAMEWORK + "setup_install"));
        assertTrue("the consent screen appears",
                device.wait(Until.hasObject(By.text("Download about 540 MB?")), SHORT));
        assertNotNull("the total download is stated",
                device.findObject(By.text("Download: about 540 MB")));
        assertNotNull("the glibc runtime is disclosed",
                device.findObject(By.textContains("glibc runtime")));
        assertNotNull("the spawn shim is disclosed",
                device.findObject(By.textContains("spawn shim")));
        assertNotNull("the installer source is named",
                device.findObject(By.textContains("install.sh")));
        assertNotNull("the Freebuff release is named",
                device.findObject(By.textContains("136 MB")));

        UiObject2 preview = device.findObject(By.res(FRAMEWORK + "setup_consent_command"));
        assertNotNull("the consent shows the exact command", preview);
        assertEquals("the preview is the recipe's install command",
                FreebuffAgent.INSTALL_COMMAND, preview.getText());

        assertNotNull("start", device.findObject(By.text("Start setup")));
        assertNotNull("cancel", device.findObject(By.text("Cancel")));
        shot("02-consent.png");

        Scrolling.click(device, By.res(FRAMEWORK + "setup_secondary"));
        assertTrue("cancel returns to home",
                device.wait(Until.hasObject(By.text("TERMUX READINESS")), SHORT));
    }

    @Test
    public void cCheckRendersTheStatusCard() throws Exception {
        Scrolling.click(device, By.res(FRAMEWORK + "setup_check"));
        assertTrue("Termux returns and the result screen appears",
                device.wait(Until.hasObject(By.text("Check freebuff")), LONG));
        assertTrue("the status card shows the installed agent",
                device.wait(Until.hasObject(By.text("Installed")), LONG));
        assertNotNull("the package state is shown",
                device.findObject(By.textContains("Package: installed")));
        assertNotNull("the glibc runtime and shim are shown",
                device.findObject(By.textContains("Runtime: glibc+shim")));
        assertNotNull("the version is shown",
                device.findObject(By.textContains("Version:")));

        assertTrue("the result pane carries the check contract",
                device.wait(Until.hasObject(
                        By.textContains("SETUP_INSTALLED=true")), SHORT));
        String report = TerminalPane.screenText();
        assertNotNull("the pane is in the resumed activity", report);
        assertTrue("the check reports the glibc runtime",
                report.contains("SETUP_RUNTIME=glibc+shim"));
        assertTrue("the result is a success",
                device.hasObject(By.text("Finished successfully.")));
        assertNotNull("copy output", Scrolling.find(device, By.text("Copy output")));

        assertTrue("the check stays in the app",
                device.hasObject(By.pkg(PACKAGE)));
        shot("03-check.png");
    }

    private boolean waitForEnabled(String resource, long timeout) {
        long deadline = SystemClock.uptimeMillis() + timeout;
        while (SystemClock.uptimeMillis() < deadline) {
            UiObject2 object = device.findObject(By.res(resource));
            if (object != null && object.isEnabled()) {
                return true;
            }
            SystemClock.sleep(200);
        }
        return false;
    }

    private void shot(String name) throws Exception {
        File dir = new File(InstrumentationRegistry.getInstrumentation()
                .getTargetContext().getExternalFilesDir(null), "screenshots");
        assertTrue("screenshot directory", dir.isDirectory() || dir.mkdirs());
        assertTrue("screenshot " + name, device.takeScreenshot(new File(dir, name)));
    }
}
