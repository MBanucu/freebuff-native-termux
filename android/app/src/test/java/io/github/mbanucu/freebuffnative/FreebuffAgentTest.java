package io.github.mbanucu.freebuffnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import io.github.mbanucu.termux.setup.Capability;
import io.github.mbanucu.termux.setup.SetupAgentValidator;

import org.junit.Test;

/** Device-free checks for the Freebuff recipe. */
public final class FreebuffAgentTest {

    @Test
    public void recipePassesValidation() {
        SetupAgentValidator.validate(new FreebuffAgent());
    }

    @Test
    public void checkCommandEmitsTheSetupContract() {
        FreebuffAgent agent = new FreebuffAgent();
        assertTrue(agent.checkCommand().contains("freebuff-native --check"));
        assertTrue(agent.checkCommand().contains("SETUP_INSTALLED"));
    }

    @Test
    public void consentPreviewsTheInstallCommand() {
        FreebuffAgent agent = new FreebuffAgent();
        assertTrue(agent.installCommand().contains("freebuff-native --download"));
        assertEquals(agent.installCommand(), agent.consent().commandPreview());
        assertTrue(agent.capabilities().contains(Capability.PURGE));
    }
}
