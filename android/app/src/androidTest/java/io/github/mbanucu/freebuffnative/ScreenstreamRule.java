package io.github.mbanucu.freebuffnative;

import android.os.Bundle;
import android.util.Log;

import androidx.test.platform.app.InstrumentationRegistry;
import androidx.test.uiautomator.UiDevice;

import org.junit.rules.TestWatcher;
import org.junit.runner.Description;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * The instrumentation's screenstream bridge: one mark per test and the
 * out-of-app gesture the in-process UiAutomator cannot own.
 *
 * <p>screenstream's {@code ui_marker} call returns the device clock, and a mark
 * in {@code run.json} is placed at {@code device_ns - recording_from_ns} in the
 * MP4.  The host side ({@code test/android-e2e.py}) passes a run tag with
 * {@code -e screenstreamRun TAG}, so marks from one run never mix with another's.
 *
 * <p>Marking is best effort: a missing screenstream package or a run without the
 * extra writes nothing and the test still runs.  The host checks that the marks
 * it expected arrived.
 */
final class ScreenstreamRule extends TestWatcher {

    private static final String TAG = "ScreenstreamRule";
    private static final String AUTHORITY =
            "content://io.github.mbanucu.screenstream.control";
    private static final Pattern DEVICE_NS = Pattern.compile("\\bdevice_ns=(\\d+)");
    private static final Pattern MARK_N = Pattern.compile("\\bn=(\\d+)");
    private static final Pattern REVISION = Pattern.compile("\\brevision=(\\d+)");

    private Description test;

    @Override
    protected void starting(Description description) {
        test = description;
    }

    /** Mark the current test after its {@code @Before} has opened the app. */
    void markTest() {
        write("start", test);
    }

    /**
     * Dismiss the system permission dialog through screenstream's {@code
     * ui_sequence}.
     *
     * <p>The dialog belongs to the platform, not this app, so it is the step the
     * recording's gesture surface owns.  Returns false when no screenstream run
     * is active (a manual {@code am instrument}), and the caller keeps its
     * in-process fallback.
     */
    static boolean pressBack() {
        Bundle arguments = InstrumentationRegistry.getArguments();
        String tag = arguments.getString("screenstreamRun");
        if (tag == null || tag.isEmpty()) {
            return false;
        }
        try {
            UiDevice device = UiDevice.getInstance(
                    InstrumentationRegistry.getInstrumentation());
            String reply = device.executeShellCommand(
                    "content call --uri " + AUTHORITY + " --method ui_sequence"
                            + " --extra script:s:back");
            return reply.contains("result=0");
        } catch (Exception error) {
            Log.w(TAG, "screenstream could not press back: " + error);
            return false;
        }
    }

    @Override
    protected void failed(Throwable error, Description description) {
        write("failed", description);
    }

    private static void write(String kind, Description description) {
        if (description == null) {
            return;
        }
        Bundle arguments = InstrumentationRegistry.getArguments();
        String tag = arguments.getString("screenstreamRun");
        if (tag == null || tag.isEmpty()) {
            return;
        }
        String name = description.getClassName() + "#" + description.getMethodName();
        try {
            UiDevice device = UiDevice.getInstance(
                    InstrumentationRegistry.getInstrumentation());
            String reply = device.executeShellCommand(
                    "content call --uri " + AUTHORITY + " --method ui_marker");
            Matcher ns = DEVICE_NS.matcher(reply);
            if (!ns.find()) {
                return;
            }
            String line = kind + "\t" + name + "\t" + ns.group(1)
                    + "\t" + group(MARK_N, reply) + "\t" + group(REVISION, reply)
                    + "\n";
            append(tag, line);
        } catch (Exception error) {
            Log.w(TAG, "no screenstream mark for " + name + ": " + error);
        }
    }

    private static String group(Pattern pattern, String text) {
        Matcher matcher = pattern.matcher(text);
        return matcher.find() ? matcher.group(1) : "";
    }

    private static synchronized void append(String tag, String line) throws IOException {
        File directory = InstrumentationRegistry.getInstrumentation()
                .getTargetContext().getExternalFilesDir(null);
        if (directory == null || (!directory.isDirectory() && !directory.mkdirs())) {
            return;
        }
        File file = new File(directory, "screenstream-" + tag + ".tsv");
        try (FileOutputStream out = new FileOutputStream(file, true)) {
            out.write(line.getBytes(StandardCharsets.UTF_8));
        }
    }
}
