package io.github.mbanucu.freebuffnative;

import android.app.UiAutomation;
import android.os.Build;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import android.util.Log;

import androidx.test.platform.app.InstrumentationRegistry;

import org.junit.rules.TestWatcher;
import org.junit.runner.Description;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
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
 * <p>The shell call runs through {@link UiAutomation}, not
 * {@code UiDevice.executeShellCommand}: the latter returns stdout only, and a
 * failed {@code content} call writes its exception to stderr.  The error stream
 * is appended to the reply and, when the reply still has no {@code device_ns},
 * written as a diagnostic row next to the marks.  The host turns those rows into
 * the failure message instead of only saying "no marks".
 *
 * <p>The recording's clock and this process's {@link SystemClock#elapsedRealtimeNanos()}
 * are both {@code CLOCK_BOOTTIME}, so a failed control call falls back to the
 * test process's clock rather than dropping the mark.  Each mark names its
 * clock ({@code ui_marker} or {@code device_elapsed}); the host records that in
 * {@code run.json}, so a fallback frame is never mistaken for a snapshot.
 *
 * <p>Marking is best effort: a missing screenstream package or a run without the
 * extra writes nothing and the test still runs.  The host checks that the marks
 * it expected arrived.
 */
final class ScreenstreamRule extends TestWatcher {

    private static final String TAG = "ScreenstreamRule";
    private static final String AUTHORITY =
            "content://io.github.mbanucu.screenstream.control";
    /**
     * UI Automator suppresses every other accessibility service unless it
     * connects with this flag, and screenstream's recorder is one of those
     * services.  The runner sets the same value before any test runs; the shell
     * call asks for it too so both share one UiAutomation instance.
     */
    private static final int UI_AUTOMATION_FLAGS =
            UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES;
    private static final int REPLY_LIMIT = 400;
    private static final String CLOCK_MARKER = "ui_marker";
    private static final String CLOCK_ELAPSED = "device_elapsed";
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
            String reply = shell(
                    "content call --uri " + AUTHORITY + " --method ui_sequence"
                            + " --extra script:s:back");
            if (reply.contains("result=0")) {
                return true;
            }
            diagnose(tag, "pressBack",
                    "ui_sequence reply without result=0: " + oneLine(reply));
            return false;
        } catch (Exception error) {
            diagnose(tag, "pressBack", "ui_sequence failed: " + describe(error));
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
        long started = SystemClock.elapsedRealtimeNanos();
        String line = null;
        try {
            String reply = shell(
                    "content call --uri " + AUTHORITY + " --method ui_marker");
            Matcher ns = DEVICE_NS.matcher(reply);
            if (ns.find()) {
                line = markLine(kind, name, ns.group(1), group(MARK_N, reply),
                        group(REVISION, reply), CLOCK_MARKER);
            } else {
                diagnose(tag, name,
                        "ui_marker reply without device_ns: " + oneLine(reply));
            }
        } catch (Exception error) {
            diagnose(tag, name, "ui_marker failed: " + describe(error));
        }
        if (line == null) {
            // Same CLOCK_BOOTTIME domain as the frame sidecar: no host fit.
            line = markLine(kind, name, Long.toString(started), "", "",
                    CLOCK_ELAPSED);
        }
        try {
            append(tag, line);
        } catch (IOException error) {
            Log.w(TAG, "could not write the screenstream mark for " + name
                    + ": " + error);
        }
    }

    private static String markLine(String kind, String name, String deviceNs,
            String n, String revision, String clock) {
        return kind + "\t" + name + "\t" + deviceNs + "\t" + n + "\t" + revision
                + "\t" + clock + "\n";
    }

    /** Keep the reason a mark has no snapshot, next to the marks it explains. */
    private static void diagnose(String tag, String name, String message) {
        String flat = oneLine(message);
        Log.w(TAG, name + ": " + flat);
        try {
            append(tag, "diag\t" + name + "\t" + flat + "\n");
        } catch (IOException error) {
            Log.w(TAG, "could not write the screenstream diagnostic: " + error);
        }
    }

    private static String group(Pattern pattern, String text) {
        Matcher matcher = pattern.matcher(text);
        return matcher.find() ? matcher.group(1) : "";
    }

    /**
     * Run one control call and return both streams.
     *
     * <p>{@code content} writes provider failures to stderr.  API 34 added
     * {@link UiAutomation#executeShellCommandRwe(String)}, which returns the
     * error stream as a third descriptor; the one-descriptor form is kept for a
     * device that predates it.
     */
    private static String shell(String command) throws IOException {
        UiAutomation automation = InstrumentationRegistry.getInstrumentation()
                .getUiAutomation(UI_AUTOMATION_FLAGS);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            ParcelFileDescriptor[] pipes = automation.executeShellCommandRwe(command);
            closeQuietly(pipes[1]);
            String stdout = read(pipes[0]);
            String stderr = read(pipes[2]);
            return stderr.isEmpty() ? stdout : stdout + "\n[stderr] " + stderr;
        }
        try (ParcelFileDescriptor pipe = automation.executeShellCommand(command)) {
            return read(pipe);
        }
    }

    private static String read(ParcelFileDescriptor descriptor) throws IOException {
        try (InputStream stream =
                     new ParcelFileDescriptor.AutoCloseInputStream(descriptor)) {
            ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            byte[] buffer = new byte[1024];
            int count;
            while ((count = stream.read(buffer)) != -1) {
                bytes.write(buffer, 0, count);
            }
            return new String(bytes.toByteArray(), StandardCharsets.UTF_8);
        }
    }

    private static void closeQuietly(ParcelFileDescriptor descriptor) {
        if (descriptor == null) {
            return;
        }
        try {
            descriptor.close();
        } catch (IOException ignored) {
            // The child is gone either way; nothing useful to report.
        }
    }

    private static String describe(Throwable error) {
        return error.getClass().getName() + ": "
                + oneLine(String.valueOf(error.getMessage()));
    }

    private static String oneLine(String text) {
        String flat = text.replace('\t', ' ').replace('\n', ' ').replace('\r', ' ')
                .trim();
        return flat.length() <= REPLY_LIMIT
                ? flat
                : flat.substring(0, REPLY_LIMIT) + "...";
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
