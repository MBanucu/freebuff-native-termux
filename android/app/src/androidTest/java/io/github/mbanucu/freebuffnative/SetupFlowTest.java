package io.github.mbanucu.freebuffnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.os.Build;

import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import androidx.test.uiautomator.By;
import androidx.test.uiautomator.UiDevice;
import androidx.test.uiautomator.UiObject2;
import androidx.test.uiautomator.Until;

import org.junit.Before;
import org.junit.FixMethodOrder;
import org.junit.Rule;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.junit.runners.MethodSorters;

import java.io.File;
import java.util.regex.Pattern;

/**
 * Drives the shared setup shell on a device through accessibility, not through
 * screenshots.
 *
 * <p>UI Automator subscribes to accessibility events, so every wait here
 * resolves the moment the UI changes; there is nothing to poll and no sleep.
 * The shell builds only the selected destination, so a test opens the
 * hamburger menu and asserts the page title before it uses a page's actions.
 * The Termux side is real: the check goes out as a RUN_COMMAND and its result
 * has to come back before the assertion passes.
 *
 * <p>Runs with {@code adb shell am instrument}; see test/android-e2e.py.
 */
@RunWith(AndroidJUnit4.class)
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
public final class SetupFlowTest {

    private static final String PACKAGE = "io.github.mbanucu.freebuffnative";
    private static final String PERMISSION = "com.termux.permission.RUN_COMMAND";
    private static final String FRAMEWORK = PACKAGE + ":id/";
    private static final long SHORT = 10_000;
    private static final long LONG = 120_000;

    private UiDevice device;

    @Rule
    public final ScreenstreamRule screenstream = new ScreenstreamRule();

    @Before
    public void openApp() throws Exception {
        device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation());
        device.executeShellCommand("pm grant " + PACKAGE + " " + PERMISSION);
        device.executeShellCommand("am start -W --activity-clear-task -n "
                + PACKAGE + "/.MainActivity");
        assertTrue("the app starts on the Overview page",
                device.wait(Until.hasObject(By.res(FRAMEWORK + "setup_page_title")
                        .text("Overview")), 20_000));
        assertTrue("the shell shows the readiness summary",
                device.wait(Until.hasObject(
                        By.res(FRAMEWORK + "setup_readiness")), 20_000));
        assertTrue("the Overview primary action is ready once the preflight grants RUN_COMMAND",
                Navigation.waitForEnabled(device, FRAMEWORK + "setup_install", 20_000));
        // The app is on screen, so the frame at this mark shows the state the
        // test starts from.  The host maps the test name to this device_ns.
        screenstream.markTest();
    }

    @Test
    public void aHomeShowsPreflightStatusAndActions() throws Exception {
        Navigation.assertPage(device, "Overview");
        assertNotNull("the readiness summary", device.findObject(
                By.res(FRAMEWORK + "setup_readiness")));
        assertNotNull("the summary reports Termux ready",
                device.findObject(By.text("Termux is ready")));
        assertNotNull("status card", device.findObject(By.text("AGENT STATUS")));
        assertNotNull("no check has run yet",
                device.findObject(By.text("Not checked yet.")));
        UiObject2 install = Scrolling.find(device, By.res(FRAMEWORK + "setup_install"));
        assertNotNull("install is the Overview primary action", install);
        assertEquals("the primary action names the recipe",
                "Install freebuff", install.getText());
        assertTrue("install is enabled", install.isEnabled());
        assertNotNull("Setup details",
                Scrolling.find(device, By.text("Setup details")));
        assertNotNull("the hamburger menu is in the top bar",
                device.findObject(By.res(FRAMEWORK + "setup_menu")));
        shot("01-main.png");

        Navigation.open(device, "setup_menu_setup", "Setup");
        assertNotNull("the full readiness card",
                Scrolling.find(device, By.res(FRAMEWORK + "setup_preflight")));
        assertNull("the Overview summary is not built on Setup",
                device.findObject(By.res(FRAMEWORK + "setup_readiness")));
        assertNotNull("the preflight names Termux",
                Scrolling.find(device, By.text("Termux")));
        assertNotNull("the preflight names the permission",
                Scrolling.find(device, By.text("RUN_COMMAND permission")));
        assertNotNull("the preflight names allow-external-apps",
                Scrolling.find(device, By.text("allow-external-apps")));
        assertNotNull("the preflight reports ready",
                Scrolling.find(device, By.text("Ready")));
        assertNotNull("install is the Setup maintenance action",
                Scrolling.find(device, By.res(FRAMEWORK + "setup_install")));
        assertNotNull("check is the Setup maintenance action",
                Scrolling.find(device, By.res(FRAMEWORK + "setup_check")));
        assertNotNull("uninstall lives on Setup",
                Scrolling.find(device, By.res(FRAMEWORK + "setup_uninstall")));
        assertNotNull("refresh lives on Setup",
                Scrolling.find(device, By.res(FRAMEWORK + "setup_refresh")));
        assertNull("grant is not offered while the permission is granted",
                device.findObject(By.res(FRAMEWORK + "setup_grant")));

        Navigation.open(device, "setup_menu_tools", "Tools");
        assertNull("the Setup maintenance actions are not built on Tools",
                device.findObject(By.res(FRAMEWORK + "setup_check")));
        assertNotNull("the Tools page explains diagnostics",
                Scrolling.find(device, By.textContains("Diagnostics lists the app, framework")));
        Scrolling.click(device, By.res(FRAMEWORK + "setup_diagnostics"));
        UiObject2 diagnostics = device.wait(Until.findObject(
                By.textContains("Recipe: freebuff (freebuff)")), SHORT);
        assertNotNull("diagnostics opens with the Freebuff recipe", diagnostics);
        assertTrue("diagnostics lists the recipe capabilities",
                diagnostics.getText().contains(
                        "Capabilities: Open agent, Data purge, Diagnostics"));
        Scrolling.click(device, By.text(Pattern.compile("(?i)close")));
        assertTrue("diagnostics closes", device.wait(Until.gone(
                By.textContains("Recipe: freebuff (freebuff)")), SHORT));

        Navigation.open(device, "setup_menu_help", "Help");
        assertNotNull("the Help page has its intro", Scrolling.find(device,
                By.text("Short explanations for the checks and actions in this app.")));
        assertNotNull("the Help page groups topics", Scrolling.find(device,
                By.text("BEFORE YOU START")));
    }

    @Test
    public void bConsentShowsTheDownloadSourcesAndCommand() throws Exception {
        Navigation.open(device, "setup_menu_setup", "Setup");
        Scrolling.click(device, By.res(FRAMEWORK + "setup_install"));
        assertTrue("the consent screen appears",
                device.wait(Until.hasObject(By.text("Download about 540 MB?")), SHORT));
        assertNotNull("the total download is stated",
                device.findObject(By.text("Download: about 540 MB")));
        assertNotNull("the glibc runtime is disclosed",
                device.findObject(By.textContains("glibc runtime")));
        assertNotNull("the spawn shim is disclosed",
                device.findObject(By.textContains("spawn shim")));
        assertNotNull("the installer source is named",
                device.findObject(By.textContains("install.sh")));
        assertNotNull("the Freebuff release is named",
                device.findObject(By.textContains("136 MB")));

        UiObject2 preview = Scrolling.find(
                device, By.res(FRAMEWORK + "setup_consent_command"));
        assertNotNull("the consent shows the exact command", preview);
        assertEquals("the preview is the recipe's install command",
                FreebuffAgent.INSTALL_COMMAND, preview.getText());

        assertNotNull("start", device.findObject(By.text("Start setup")));
        assertNotNull("cancel", device.findObject(By.text("Cancel")));
        shot("02-consent.png");

        Scrolling.click(device, By.res(FRAMEWORK + "setup_secondary"));
        assertTrue("cancel returns to Setup",
                device.wait(Until.hasObject(By.res(FRAMEWORK + "setup_page_title")
                        .text("Setup")), SHORT));
        assertNull("the consent screen is gone",
                device.findObject(By.text("Download about 540 MB?")));
        assertNotNull("the Setup page is built again",
                Scrolling.find(device, By.res(FRAMEWORK + "setup_preflight")));
    }

    @Test
    public void cCheckRendersTheStatusCard() throws Exception {
        Navigation.open(device, "setup_menu_setup", "Setup");
        Scrolling.click(device, By.res(FRAMEWORK + "setup_check"));
        assertTrue("Termux returns and the result screen appears",
                device.wait(Until.hasObject(By.text("Check freebuff")), LONG));
        assertTrue("the merged Result card shows the installed agent",
                device.wait(Until.hasObject(By.text("Installed")), LONG));
        assertNotNull("the package state is shown",
                device.findObject(By.textContains("Package: installed")));
        assertNotNull("the glibc runtime and shim are shown",
                device.findObject(By.textContains("Runtime: glibc+shim")));
        assertNotNull("the version is shown",
                device.findObject(By.textContains("Version:")));

        assertNotNull("the Result card is the check summary",
                device.findObject(By.res(FRAMEWORK + "setup_status")));
        assertNotNull("the result offers another check",
                Scrolling.find(device, By.text("Check again")));
        assertNull("a status-only check has no raw terminal",
                device.findObject(By.res(FRAMEWORK + "setup_terminal")));
        assertNull("a status-only check has no raw output",
                device.findObject(By.text("Show raw output")));
        assertNull("a status-only check has no copy action",
                device.findObject(By.desc("Copy output")));

        assertTrue("the check stays in the app",
                device.hasObject(By.pkg(PACKAGE)));
        shot("03-check.png");

        device.pressBack();
        assertTrue("Back returns to the Setup page",
                device.wait(Until.hasObject(By.res(FRAMEWORK + "setup_page_title")
                        .text("Setup")), SHORT));
        assertNotNull("uninstall is available after the check",
                Scrolling.find(device, By.res(FRAMEWORK + "setup_uninstall")));
        assertNotNull("the Setup status still reports the agent",
                Scrolling.find(device, By.text("Installed")));

        Navigation.open(device, "setup_menu_overview", "Overview");
        UiObject2 open = Scrolling.find(device, By.res(FRAMEWORK + "setup_open"));
        assertNotNull("an installed agent makes Open the Overview primary action", open);
        assertEquals("the primary action names the recipe", "Open freebuff", open.getText());
        assertNotNull("the Overview status reports the installed agent",
                Scrolling.find(device, By.text("Installed")));
    }

    @Test
    public void dMenuAndAboutShowThePackagedVersionAndRecipe() throws Exception {
        Context context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        PackageManager manager = context.getPackageManager();
        PackageInfo info = manager.getPackageInfo(PACKAGE, 0);
        long versionCode = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
                ? info.getLongVersionCode() : info.versionCode;
        assertNotNull("the packaged app has a versionName", info.versionName);
        assertTrue("the packaged app has a versionCode", versionCode > 0);
        String footerVersion = info.versionName + " (" + versionCode + ")";
        String aboutVersion = info.versionName + " · build " + versionCode;
        String appLabel = manager.getApplicationInfo(PACKAGE, 0)
                .loadLabel(manager).toString();
        String frameworkVersion = context.getString(
                io.github.mbanucu.R.string.setup_framework_version);
        String footer = appLabel + "\nVersion " + footerVersion
                + " · Framework " + frameworkVersion;

        Navigation.openMenu(device);
        UiObject2 footerObject = device.wait(
                Until.findObject(By.res(FRAMEWORK + "setup_menu_footer")), SHORT);
        assertNotNull("the menu footer is shown", footerObject);
        assertEquals("the footer carries the packaged app version and the framework version",
                footer, footerObject.getContentDescription());

        footerObject.click();
        Navigation.assertPage(device, "About");
        assertEquals("About shows the packaged app version",
                aboutVersion, aboutField("setup_about_version"));
        assertEquals("About shows the framework version",
                frameworkVersion, aboutField("setup_about_framework"));
        assertEquals("About shows the packaged app label",
                appLabel, aboutField("setup_about_app"));
        assertEquals("About shows the packaged package name",
                PACKAGE, aboutField("setup_about_package"));
        assertEquals("About names the Freebuff agent",
                "freebuff", aboutField("setup_about_recipe"));
        assertNotNull("About labels the recipe as the agent",
                Scrolling.find(device, By.text("AGENT")));
        assertEquals("About shows the Freebuff capabilities",
                "Open agent, Data purge, Diagnostics",
                aboutField("setup_about_capabilities"));
        assertNotNull("About can copy the support info",
                Scrolling.find(device, By.desc("Copy support info")));
        shot("06-about.png");
    }

    private String aboutField(String id) {
        UiObject2 field = Scrolling.find(device, By.res(FRAMEWORK + id));
        assertNotNull("About field " + id, field);
        return field.getText();
    }

    private void shot(String name) throws Exception {
        File dir = new File(InstrumentationRegistry.getInstrumentation()
                .getTargetContext().getExternalFilesDir(null), "screenshots");
        assertTrue("screenshot directory", dir.isDirectory() || dir.mkdirs());
        assertTrue("screenshot " + name, device.takeScreenshot(new File(dir, name)));
    }
}
