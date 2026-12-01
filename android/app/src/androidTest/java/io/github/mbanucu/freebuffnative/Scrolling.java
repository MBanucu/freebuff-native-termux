package io.github.mbanucu.freebuffnative;

import android.graphics.Rect;

import androidx.test.uiautomator.BySelector;
import androidx.test.uiautomator.UiDevice;
import androidx.test.uiautomator.UiObject2;

/**
 * Scrolls the framework's page until a view is on screen.
 *
 * <p>The shared screens build one ScrollView per page.  A consent or result
 * page can be taller than a phone, so a selector may find the view while its
 * bounds are still outside the display.  UiObject2.click() uses those bounds,
 * so the helpers here move the page first and never click an off-screen point.
 */
final class Scrolling {

    private Scrolling() {
    }

    /** The object, scrolled into view, or null when the selector never matches. */
    static UiObject2 find(UiDevice device, BySelector selector) {
        UiObject2 object = device.findObject(selector);
        if (object == null) {
            return null;
        }
        int width = device.getDisplayWidth();
        int height = device.getDisplayHeight();
        for (int attempt = 0; attempt < 12; attempt++) {
            Rect bounds = object.getVisibleBounds();
            if (bounds.height() > 0 && bounds.top >= 0 && bounds.bottom <= height) {
                return object;
            }
            if (bounds.height() == 0 && bounds.top >= height) {
                device.swipe(width / 2, height * 3 / 4, width / 2, height / 4, 20);
            } else if (bounds.height() == 0 && bounds.bottom <= 0) {
                device.swipe(width / 2, height / 4, width / 2, height * 3 / 4, 20);
            } else {
                // Partially visible: nudge it away from the system bars.
                device.swipe(width / 2, height * 3 / 4, width / 2, height / 2, 20);
            }
            device.waitForIdle();
            object = device.findObject(selector);
            if (object == null) {
                return null;
            }
        }
        return object;
    }

    /** Clicks the selector after scrolling it fully on screen. */
    static void click(UiDevice device, BySelector selector) {
        UiObject2 object = find(device, selector);
        if (object == null) {
            throw new AssertionError("no view matched " + selector);
        }
        object.click();
        device.waitForIdle();
    }
}
