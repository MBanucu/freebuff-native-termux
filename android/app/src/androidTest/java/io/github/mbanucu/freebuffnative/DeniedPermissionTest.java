package io.github.mbanucu.freebuffnative;

import static org.junit.Assert.assertFalse;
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
import org.junit.Rule;
import org.junit.Test;
import org.junit.runner.RunWith;

import java.util.regex.Pattern;

/**
 * The denial path, in its own run.
 *
 * <p>Revoking a dangerous permission kills the app process, and the test runner
 * lives in that process, so this case cannot share a run with the others.  The
 * script revokes the permission before starting this class and grants it again
 * afterwards.
 *
 * <p>The readiness detail and the grant controls live on the Setup destination,
 * so the test opens the hamburger menu and asserts that page before using
 * them.  Declining the Android dialog must leave that state honest: no command
 * is sent and the preflight still reports the permission missing.
 */
@RunWith(AndroidJUnit4.class)
public final class DeniedPermissionTest {

    private static final String PACKAGE = "io.github.mbanucu.freebuffnative";
    private static final String FRAMEWORK = PACKAGE + ":id/";

    private UiDevice device;

    @Rule
    public final ScreenstreamRule screenstream = new ScreenstreamRule();

    @Before
    public void openApp() throws Exception {
        device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation());
        // No grant here on purpose: this run tests what happens without it.
        device.executeShellCommand("am start -W --activity-clear-task -n "
                + PACKAGE + "/.MainActivity");
        assertTrue("the app starts on the Overview page",
                device.wait(Until.hasObject(By.res(FRAMEWORK + "setup_page_title")
                        .text("Overview")), 20_000));
        assertTrue("the shell shows the readiness summary",
                device.wait(Until.hasObject(
                        By.res(FRAMEWORK + "setup_readiness")), 20_000));
        assertTrue("the Overview summary reports the missing permission",
                device.wait(Until.hasObject(By.text("Termux needs attention")), 20_000));

        Navigation.open(device, "setup_menu_setup", "Setup");
        assertNotNull("the full readiness card is on Setup",
                Scrolling.find(device, By.res(FRAMEWORK + "setup_preflight")));
        // The preflight is refreshed asynchronously after the activity starts;
        // the grant action only appears once the probe has recorded the
        // missing permission.
        assertNotNull("the missing grant is offered", waitForGrant(20_000));
        screenstream.markTest();
    }

    @Test
    public void asksForThePermissionAndKeepsTheDenialHonest() throws Exception {
        assertNotNull("the preflight names the permission",
                Scrolling.find(device, By.descContains("RUN_COMMAND permission")));
        assertNotNull("the preflight reports it missing",
                Scrolling.find(device,
                        By.descContains("RUN_COMMAND permission: Missing")));
        assertNotNull("Setup offers Android app settings",
                Scrolling.find(device, By.res(FRAMEWORK + "setup_open_settings")));

        UiObject2 install = Scrolling.find(device, By.res(FRAMEWORK + "setup_install"));
        UiObject2 check = Scrolling.find(device, By.res(FRAMEWORK + "setup_check"));
        assertNotNull("install action is visible", install);
        assertNotNull("check action is visible", check);
        assertFalse("install is disabled without the grant", install.isEnabled());
        assertFalse("check is disabled without the grant", check.isEnabled());

        Scrolling.click(device, By.res(FRAMEWORK + "setup_grant"));
        UiObject2 allow = device.wait(
                Until.findObject(By.text(Pattern.compile("(?i)allow"))), 10_000);
        assertNotNull("Android asks for Termux's permission", allow);

        // The permission dialog is a platform window, so the recording's
        // gesture surface dismisses it; UiAutomator's back is the fallback when
        // screenstream is not recording.
        if (!ScreenstreamRule.pressBack()) {
            device.pressBack();
        }
        // The recording's back gesture is asynchronous, so wait for the
        // platform dialog to leave before reading the refreshed page.  Without
        // this the page's pre-dialog text could match and the refreshed
        // controls could still be mid-rebuild.
        assertTrue("Android's permission dialog closes",
                Boolean.TRUE.equals(device.wait(Until.gone(
                        By.pkg("com.android.permissioncontroller")), 10_000)));
        device.waitForIdle();
        Navigation.assertPage(device, "Setup");
        assertNotNull("the permission is still reported missing",
                Scrolling.find(device,
                        By.descContains("RUN_COMMAND permission: Missing")));
        assertNotNull("the explanation still names the permission",
                Scrolling.find(device, By.textContains("RUN_COMMAND")));
        assertNotNull("the page still reports Termux is not ready",
                Scrolling.find(device,
                        By.text("Termux is not ready for a command yet.")));
        assertNotNull("the denied grant is still offered",
                Scrolling.find(device, By.res(FRAMEWORK + "setup_grant")));
        UiObject2 installAfter = Scrolling.find(
                device, By.res(FRAMEWORK + "setup_install"));
        UiObject2 checkAfter = Scrolling.find(
                device, By.res(FRAMEWORK + "setup_check"));
        assertNotNull("install is still on Setup", installAfter);
        assertNotNull("check is still on Setup", checkAfter);
        assertFalse("install stays disabled after the denial", installAfter.isEnabled());
        assertFalse("check stays disabled after the denial", checkAfter.isEnabled());
        assertNotNull("app settings is still offered",
                Scrolling.find(device, By.res(FRAMEWORK + "setup_open_settings")));
        assertFalse("no command screen was opened",
                device.hasObject(By.res(FRAMEWORK + "setup_terminal")));
    }

    /** Polls for the async preflight to offer the grant action. */
    private UiObject2 waitForGrant(long timeout) {
        long deadline = SystemClock.uptimeMillis() + timeout;
        do {
            UiObject2 grant = device.findObject(By.res(FRAMEWORK + "setup_grant"));
            if (grant != null) {
                return grant;
            }
            SystemClock.sleep(250);
        } while (SystemClock.uptimeMillis() < deadline);
        return null;
    }
}
