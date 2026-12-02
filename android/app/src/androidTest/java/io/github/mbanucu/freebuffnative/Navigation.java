package io.github.mbanucu.freebuffnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertTrue;

import android.os.SystemClock;

import androidx.test.uiautomator.By;
import androidx.test.uiautomator.UiDevice;
import androidx.test.uiautomator.UiObject2;
import androidx.test.uiautomator.Until;

/**
 * Switches the setup shell to another destination through its hamburger menu.
 *
 * <p>The shell builds only the selected page. The hamburger button is in the
 * persistent top bar, so it is the stable entry point from every page; the menu
 * rows carry stable resource ids and the page title names the destination that
 * was actually built. A test that needs Setup or Tools therefore cannot keep
 * asserting against the Overview page by accident.
 */
final class Navigation {

    private static final String FRAMEWORK = "io.github.mbanucu.freebuffnative:id/";
    private static final long SHORT = 10_000;

    private Navigation() {
    }

    /** Opens the menu and waits until its destination rows exist. */
    static void openMenu(UiDevice device) {
        UiObject2 button = device.wait(
                Until.findObject(By.res(FRAMEWORK + "setup_menu")), SHORT);
        assertNotNull("the hamburger menu is in the top bar", button);
        button.click();
        device.waitForIdle();
        assertTrue("the menu opens",
                device.wait(Until.hasObject(
                        By.res(FRAMEWORK + "setup_menu_overview")), SHORT));
    }

    /**
     * Opens a destination by its menu-row id suffix and checks the page title.
     *
     * @param row the row id after {@code setup_menu_}, for example {@code setup}
     * @param title the destination label the shell must build
     */
    static void open(UiDevice device, String row, String title) {
        openMenu(device);
        UiObject2 item = device.wait(
                Until.findObject(By.res(FRAMEWORK + row)), SHORT);
        assertNotNull("the menu offers " + title, item);
        item.click();
        device.waitForIdle();
        assertPage(device, title);
    }

    /** Waits for the page title and asserts it names the expected destination. */
    static void assertPage(UiDevice device, String title) {
        UiObject2 heading = device.wait(Until.findObject(
                By.res(FRAMEWORK + "setup_page_title").text(title)), SHORT);
        assertNotNull("the " + title + " page is built", heading);
        assertEquals("the page title names the destination", title, heading.getText());
    }

    /**
     * Waits for a page control to become enabled.
     *
     * <p>The preflight is asynchronous: a maintenance action exists as soon as
     * Setup is built but stays disabled until the probe allows commands. This
     * polls the accessibility tree rather than the screen so it works even
     * when the action is still below the fold.
     */
    static boolean waitForEnabled(UiDevice device, String resource, long timeout) {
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
}
