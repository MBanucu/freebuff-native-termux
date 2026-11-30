package io.github.mbanucu.freebuffnative;

import android.app.UiAutomation;
import android.os.Bundle;

import androidx.test.runner.AndroidJUnitRunner;
import androidx.test.uiautomator.Configurator;

/**
 * An {@link AndroidJUnitRunner} that keeps screenstream's UI recorder alive.
 *
 * <p>From API 24, {@link UiAutomation} suppresses every other accessibility
 * service unless it connects with
 * {@link UiAutomation#FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES}. UI Automator
 * reads that choice from {@link Configurator} the first time a test touches
 * {@code UiDevice}, so it has to be set before any test class runs.
 * screenstream's {@code UiService} is an ordinary accessibility service: without
 * the flag the first {@code UiDevice} stops it, and the run has a recording but
 * no {@code ui_marker} and no per-test snapshots.
 *
 * <p>The flag is set here, in the runner's {@code onCreate}, rather than in a
 * test, because the runner is the only place that is guaranteed to run before
 * the first test creates its {@code UiDevice}.
 */
public final class ScreenstreamTestRunner extends AndroidJUnitRunner {

    @Override
    public void onCreate(Bundle arguments) {
        Configurator.getInstance().setUiAutomationFlags(
                UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES);
        super.onCreate(arguments);
    }
}
