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
 * <p>The shared screens build one ScrollView per page.  A consent, result or
 * home destination page can be taller than a phone, so a selector may find the
 * view while its bounds are still outside the display, or the view may not be
 * in the accessibility tree until the page scrolls.  UiObject2.click() uses
 * screen bounds, so the helpers here move the page first and never click an
 * off-screen point.
 *
 * <p>Full-screen pages make that ScrollView the {@code setup_root}.  On the
 * navigation shell the root is the top bar and content frame instead, and the
 * scrollable page lives below {@code setup_content}; {@link #page} finds it
 * without assuming which shape is on screen.
 */
final class Scrolling {

    private static final String ROOT =
            "io.github.mbanucu.freebuffnative:id/setup_root";
    private static final String TERMINAL =
            "io.github.mbanucu.terminal.TerminalView";
    private static final int ATTEMPTS = 4;
    private static final int DRAG_STEPS = 100;
    private static final float EDGE_INSET = 0.08f;
    private static final float TERMINAL_GAP = 0.02f;

    private Scrolling() {
    }

    /** The object, scrolled into view, or null when the selector never matches. */
    static UiObject2 find(UiDevice device, BySelector selector) {
        UiObject2 object = device.findObject(selector);
        if (visible(object)) {
            return object;
        }
        UiObject2 page = page(device);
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
                scroll(device, page, direction);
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

    /**
     * Scrolls the page with a drag that starts outside a visible terminal.
     *
     * <p>AAT 0.3.3 calls {@code requestDisallowInterceptTouchEvent(true)} when
     * a gesture starts inside the terminal, so {@link UiObject2#scroll} — whose
     * gesture starts at the ScrollView centre — only scrolls terminal history
     * on a result page.  Drag inside the free band above or below the terminal
     * instead.  The centre gesture remains the fallback for pages without one.
     */
    private static void scroll(UiDevice device, UiObject2 page, Direction direction) {
        Rect bounds = page.getVisibleBounds();
        Rect terminal = terminal(device, bounds);
        if (terminal == null) {
            page.scroll(direction, 0.8f);
            return;
        }
        // Leave the top and bottom of the page alone: an edge drag can be a
        // system gesture, and the gap keeps the touch clear of the terminal.
        int edge = Math.max(1, Math.round(bounds.height() * EDGE_INSET));
        int gap = Math.max(1, Math.round(bounds.height() * TERMINAL_GAP));
        int top = bounds.top + edge;
        int bottom = bounds.bottom - edge;
        int above = Math.min(bottom, terminal.top - gap) - top;
        int below = bottom - Math.max(top, terminal.bottom + gap);
        if (above <= 0 && below <= 0) {
            throw new AssertionError("the terminal leaves no page drag start: page="
                    + bounds.toShortString() + " terminal=" + terminal.toShortString());
        }
        int startY;
        int endY;
        if (above > 0 && (below <= 0 || above >= below)) {
            if (direction == Direction.DOWN) {
                startY = top + above;
                endY = top;
            } else {
                startY = top;
                endY = top + above;
            }
        } else {
            int belowTop = bottom - below;
            if (direction == Direction.DOWN) {
                startY = bottom;
                endY = belowTop;
            } else {
                startY = belowTop;
                endY = bottom;
            }
        }
        device.swipe(bounds.centerX(), startY, bounds.centerX(), endY, DRAG_STEPS);
    }

    /** The visible part of the terminal host view inside the page, or null. */
    private static Rect terminal(UiDevice device, Rect page) {
        UiObject2 host = device.findObject(By.clazz(TERMINAL));
        if (host == null) {
            return null;
        }
        Rect visible = host.getVisibleBounds();
        if (visible.width() <= 0 || visible.height() <= 0
                || !Rect.intersects(page, visible)) {
            return null;
        }
        return visible;
    }

    /**
     * The scrollable page, whether the root itself scrolls or a destination
     * page is nested in the shell's content frame.
     */
    private static UiObject2 page(UiDevice device) {
        UiObject2 root = device.findObject(By.res(ROOT));
        if (root != null && root.isScrollable()) {
            return root;
        }
        Rect outer = root == null ? null : root.getVisibleBounds();
        UiObject2 best = null;
        int bestArea = 0;
        for (UiObject2 candidate : device.findObjects(By.scrollable(true))) {
            Rect bounds = candidate.getVisibleBounds();
            if (bounds.width() <= 0 || bounds.height() <= 0) {
                continue;
            }
            if (outer != null && !Rect.intersects(outer, bounds)) {
                continue;
            }
            int area = bounds.width() * bounds.height();
            if (area > bestArea) {
                best = candidate;
                bestArea = area;
            }
        }
        return best != null ? best : root;
    }

    private static boolean visible(UiObject2 object) {
        if (object == null) {
            return false;
        }
        Rect bounds = object.getVisibleBounds();
        return bounds.height() > 0 && bounds.width() > 0;
    }
}
