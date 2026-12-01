package io.github.mbanucu.freebuffnative;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Typeface;
import android.net.Uri;
import android.os.Bundle;
import android.util.Log;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import io.github.mbanucu.terminal.TerminalView;
import io.github.mbanucu.termux.TermuxChecks;
import io.github.mbanucu.termux.TermuxCommand;
import io.github.mbanucu.termux.TermuxContract;

/**
 * Setup companion for freebuff-native.
 *
 * <p>It owns no code that installs anything: it explains the download, asks for
 * consent, and sends one command to Termux through RUN_COMMAND.  Every state it
 * shows comes from running the installer's own {@code --check} in Termux.
 */
@SuppressLint("SdCardPath") // the Termux paths are fixed by Termux, not by us
public final class MainActivity extends Activity implements RunCommandReceiver.Listener {

    private static final int REQUEST_RUN_COMMAND = 1;
    private static final String TAG = "FreebuffNative";

    // Package-private: FreebuffAgent reads the existing commands until the
    // shared screens replace this activity.
    static final String CHECK_COMMAND = "freebuff-native --check";

    static final String SETUP_COMMAND =
            "curl -fsSL https://mbanucu.github.io/freebuff-native-termux/install.sh | bash"
                    + " && pkg install -y freebuff-native"
                    + " && freebuff-native --download";

    private TextView status;
    private TerminalView output;
    private Button copyLog;
    private boolean hasResult;
    private Runnable pending;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(buildUi());
    }

    @Override
    protected void onResume() {
        super.onResume();
        RunCommandReceiver.setListener(this);
        refresh();
    }

    @Override
    protected void onPause() {
        RunCommandReceiver.setListener(null);
        super.onPause();
    }

    // --- ui ------------------------------------------------------------------

    private View buildUi() {
        int pad = dp(20);

        LinearLayout column = new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        column.setPadding(pad, pad, pad, pad);

        TextView title = new TextView(this);
        title.setText(R.string.app_name);
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 26);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        column.addView(title);

        TextView tagline = new TextView(this);
        tagline.setText(R.string.tagline);
        tagline.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        tagline.setPadding(0, dp(6), 0, dp(16));
        column.addView(tagline);

        status = new TextView(this);
        status.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        status.setTypeface(Typeface.DEFAULT_BOLD);
        status.setPadding(0, 0, 0, dp(16));
        column.addView(status);

        column.addView(button(R.string.action_install, v -> confirmSetup()));
        column.addView(button(R.string.action_check, v -> runCheck()));
        column.addView(button(R.string.action_open, v -> openTermux()));

        TextView hint = new TextView(this);
        hint.setText(R.string.hint);
        hint.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        hint.setPadding(0, dp(16), 0, dp(8));
        hint.setTextIsSelectable(true);
        column.addView(hint);

        copyLog = new Button(this);
        copyLog.setText(R.string.action_copy_output);
        copyLog.setAllCaps(false);
        copyLog.setVisibility(View.GONE);
        copyLog.setOnClickListener(v -> copyOutput());
        LinearLayout.LayoutParams copyParams = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        copyParams.gravity = Gravity.END;
        copyParams.bottomMargin = dp(8);
        copyLog.setLayoutParams(copyParams);
        column.addView(copyLog);

        // The command output is a read-only log pane, not an editor: AAT keeps
        // the scrollback, selection copy and row nodes, and opens no keyboard.
        output = new TerminalView(this);
        output.setId(R.id.output_log);
        output.setReadOnly(true);
        output.setHistoryLimit(5000);
        output.setAnnounceOutput(true);
        output.setContentDescription(getString(R.string.output_description));
        output.setVisibility(View.GONE);
        output.setLayoutParams(new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, dp(260)));
        // The pane scrolls its own history; without this the page's ScrollView
        // would take the vertical drag and the log could not scroll back.
        output.setOnTouchListener((v, event) -> {
            int action = event.getActionMasked();
            if (action == MotionEvent.ACTION_DOWN) {
                if (v.getParent() != null) {
                    v.getParent().requestDisallowInterceptTouchEvent(true);
                }
            } else if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                if (v.getParent() != null) {
                    v.getParent().requestDisallowInterceptTouchEvent(false);
                }
            }
            return false;
        });
        column.addView(output);

        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setFitsSystemWindows(true);
        scroll.addView(column, new ScrollView.LayoutParams(
                ScrollView.LayoutParams.MATCH_PARENT, ScrollView.LayoutParams.WRAP_CONTENT));
        return scroll;
    }

    private Button button(int label, View.OnClickListener onClick) {
        Button button = new Button(this);
        button.setText(label);
        button.setAllCaps(false);
        button.setOnClickListener(onClick);
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        params.bottomMargin = dp(8);
        button.setLayoutParams(params);
        return button;
    }

    private int dp(int value) {
        return Math.round(getResources().getDisplayMetrics().density * value);
    }

    private void refresh() {
        status.setText(TermuxChecks.isTermuxInstalled(this)
                ? R.string.status_termux_installed
                : R.string.status_termux_missing);
    }

    // --- actions -------------------------------------------------------------

    private void confirmSetup() {
        if (!requireTermux()) {
            return;
        }
        new AlertDialog.Builder(this)
                .setTitle(R.string.consent_title)
                .setMessage(R.string.consent_message)
                .setNegativeButton(R.string.consent_cancel, null)
                .setPositiveButton(R.string.consent_accept,
                        (dialog, which) -> start(SETUP_COMMAND,
                                "Set up freebuff-native",
                                "Download and install freebuff-native",
                                false))
                .show();
    }

    private void runCheck() {
        if (!requireTermux()) {
            return;
        }
        start(CHECK_COMMAND, "Check freebuff-native", "Report the state of the install", true);
    }

    private void openTermux() {
        Intent launch = getPackageManager().getLaunchIntentForPackage(TermuxContract.PACKAGE);
        if (launch != null) {
            startActivity(launch);
        } else {
            showMissingDialog();
        }
    }

    private void start(String command, String label, String description, boolean background) {
        if (checkSelfPermission(TermuxContract.PERMISSION_RUN_COMMAND)
                != PackageManager.PERMISSION_GRANTED) {
            Log.i(TAG, "asking for " + TermuxContract.PERMISSION_RUN_COMMAND);
            // RUN_COMMAND is a dangerous permission owned by Termux; without it
            // startService throws and the reason looks like a settings problem.
            pending = () -> send(command, label, description, background);
            requestPermissions(
                    new String[] {TermuxContract.PERMISSION_RUN_COMMAND}, REQUEST_RUN_COMMAND);
            return;
        }
        send(command, label, description, background);
    }

    @Override
    public void onRequestPermissionsResult(int request, String[] permissions, int[] results) {
        if (request != REQUEST_RUN_COMMAND) {
            return;
        }
        Runnable next = pending;
        pending = null;
        Log.i(TAG, "permission " + (results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED
                ? "granted" : "denied"));
        if (results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED && next != null) {
            next.run();
        } else {
            showDeniedHelp();
        }
    }

    private void send(String command, String label, String description, boolean background) {
        // Only a background command reports its output back through the
        // PendingIntent; a visible one runs in the Termux window instead.
        // Current Termux picks the runner; the boolean is the older spelling of
        // the same choice and is still honoured as a fallback.
        TermuxCommand request = TermuxCommand.builder(this)
                .script(TermuxContract.DEFAULT_BASH)
                .args("-lc", command)
                .workdir(TermuxContract.DEFAULT_HOME)
                .runner(background ? "app-shell" : "terminal-session")
                .background(background)
                .sessionAction(0)
                .label(label)
                .description(description)
                .build();

        if (request.trySendTo(RunCommandReceiver.class)) {
            Log.i(TAG, "sent " + (background ? "app-shell" : "terminal-session") + ": " + label);
        } else {
            Log.w(TAG, "Termux refused the command");
            showPermissionHelp();
        }
    }

    @Override
    public void onCommandResult(String text) {
        Log.i(TAG, "result: " + text.replace("\n", " | "));
        output.setVisibility(View.VISIBLE);
        copyLog.setVisibility(View.VISIBLE);
        if (hasResult) {
            // Separate two runs without dropping the earlier output: this is a
            // log, so the previous check stays in the scrollback.
            output.appendLine("");
        }
        hasResult = true;
        // Termux output can carry CRLF; appendLine treats a trailing \r as the
        // line break and would not add one, so normalise before splitting.
        for (String line : text.replace("\r\n", "\n").split("\n", -1)) {
            output.appendLine(line);
        }
        // New output follows the bottom unless the reader scrolled away; AAT
        // announces the settled rows once instead of one event per line.
        output.setAnnounceOutput(true);
        refresh();
    }

    private void copyOutput() {
        copy(output.screenText());
        copyLog.announceForAccessibility(getString(R.string.output_copied));
        Toast.makeText(this, R.string.output_copied, Toast.LENGTH_SHORT).show();
    }

    // --- helpers -------------------------------------------------------------

    private boolean requireTermux() {
        if (TermuxChecks.isTermuxInstalled(this)) {
            return true;
        }
        showMissingDialog();
        return false;
    }

    private void showMissingDialog() {
        new AlertDialog.Builder(this)
                .setTitle(R.string.missing_title)
                .setMessage(R.string.missing_message)
                .setNegativeButton(R.string.missing_negative, null)
                .setPositiveButton(R.string.missing_positive, (dialog, which) -> openFdroid())
                .show();
    }

    private void openFdroid() {
        Intent browser = new Intent(Intent.ACTION_VIEW,
                Uri.parse("https://f-droid.org/packages/com.termux/"));
        startActivity(browser);
    }

    private void showPermissionHelp() {
        copy(TermuxContract.ALLOW_EXTERNAL_APPS_COMMAND);
        new AlertDialog.Builder(this)
                .setTitle(R.string.permission_title)
                .setMessage(getString(R.string.permission_message)
                        + "\n\n" + TermuxContract.ALLOW_EXTERNAL_APPS_COMMAND)
                .setPositiveButton(R.string.dialog_close, null)
                .show();
    }

    private void showDeniedHelp() {
        new AlertDialog.Builder(this)
                .setTitle(R.string.permission_denied_title)
                .setMessage(R.string.permission_denied_message)
                .setNegativeButton(R.string.dialog_close, null)
                .setPositiveButton(R.string.permission_settings,
                        (dialog, which) -> startActivity(new Intent(
                                android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:" + getPackageName()))))
                .show();
    }

    private void copy(String text) {
        ClipboardManager clipboard = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
        if (clipboard != null) {
            clipboard.setPrimaryClip(ClipData.newPlainText("freebuff-native", text));
        }
    }
}
