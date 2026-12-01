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
 * bounds are still outside the display, or the view may not be in the
 * accessibility tree until the page scrolls.  UiObject2.click() uses screen
 * bounds, so the helpers here move the page first and never click an
 * off-screen point.
 */
final class Scrolling {

    private static final int ATTEMPTS = 12;

    private Scrolling() {
    }

    /** The object, scrolled into view, or null when the selector never matches. */
    static UiObject2 find(UiDevice device, BySelector selector) {
        int width = device.getDisplayWidth();
        int height = device.getDisplayHeight();
        for (int attempt = 0; attempt < ATTEMPTS; attempt++) {
            UiObject2 object = device.findObject(selector);
            if (object != null) {
                Rect visible = object.getVisibleBounds();
                if (visible.height() > 0 && visible.width() > 0) {
                    return object;
                }
                // getVisibleBounds() is empty while the node is outside the
                // display, so getBounds() is what tells the helper which way
                // the page has to move.
                Rect bounds = object.getBounds();
                if (bounds.top >= height) {
                    device.swipe(width / 2, height * 3 / 4,
                            width / 2, height / 4, 20);
                } else if (bounds.bottom <= 0) {
                    device.swipe(width / 2, height / 4,
                            width / 2, height * 3 / 4, 20);
                } else {
                    // The node overlaps the display but has no visible pixels
                    // (for example it is behind a system bar); a short scroll
                    // gives the next attempt a fresh position.
                    device.swipe(width / 2, height * 3 / 4,
                            width / 2, height / 2, 20);
                }
            } else {
                // A child that is far below the fold may not be in the
                // accessibility tree yet.  Scroll the page towards it; the
                // next findObject() sees the newly attached view.
                device.swipe(width / 2, height * 3 / 4,
                        width / 2, height / 4, 20);
            }
            device.waitForIdle();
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
}
