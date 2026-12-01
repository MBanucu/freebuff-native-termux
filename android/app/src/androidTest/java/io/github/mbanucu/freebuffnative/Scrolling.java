package io.github.mbanucu.freebuffnative;

import android.graphics.Rect;

import androidx.test.uiautomator.By;
import androidx.test.uiautomator.BySelector;
import androidx.test.uiautomator.Direction;
import androidx.test.uiautomator.UiDevice;
import androidx.test.uiautomator.UiObject2;

/**
 * Scrolls the framework's page until a view is on screen.
 *
 * <p>The shared screens build one ScrollView per page.  A consent or result
 * page can be taller than a phone, so a selector may find the view while its
 * bounds are still outside the display, or the view may not be in the
 * accessibility tree until the page scrolls.  UiObject2.click() uses screen
 * bounds, so the helpers here move the page first and never click an
 * off-screen point.
 */
final class Scrolling {

    private static final String ROOT =
            "io.github.mbanucu.freebuffnative:id/setup_root";
    private static final int ATTEMPTS = 4;

    private Scrolling() {
    }

    /** The object, scrolled into view, or null when the selector never matches. */
    static UiObject2 find(UiDevice device, BySelector selector) {
        UiObject2 object = device.findObject(selector);
        if (visible(object)) {
            return object;
        }
        UiObject2 page = device.findObject(By.res(ROOT));
        if (page == null) {
            return object;
        }
        // The page is rebuilt at the top on every transition, so the common
        // case is below the fold.  A pass up afterwards covers a target that
        // was scrolled past (for example when two findings share one page).
        Direction[] directions = {Direction.DOWN, Direction.UP};
        for (Direction direction : directions) {
            for (int attempt = 0; attempt < ATTEMPTS; attempt++) {
                // UiObject2.scroll() reports false when the gesture does move
                // the page but the view emits no scroll-finished event, which
                // is what the framework's rebuilt pages do.  Check the
                // selector after every gesture instead of trusting that flag.
                page.scroll(direction, 0.8f);
                device.waitForIdle();
                object = device.findObject(selector);
                if (visible(object)) {
                    return object;
                }
            }
        }
        return device.findObject(selector);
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

    private static boolean visible(UiObject2 object) {
        if (object == null) {
            return false;
        }
        Rect bounds = object.getVisibleBounds();
        return bounds.height() > 0 && bounds.width() > 0;
    }
}
