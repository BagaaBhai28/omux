package app.omux.android;

import org.junit.Test;
import static org.junit.Assert.*;

public class TailscaleSessionTest {
    @Test public void onlyPrivateTunnelRoutesRequestVpn() {
        for (String host : new String[]{"100.64.0.1", "100.127.255.254", "mac.team.TS.NET"}) {
            assertTrue(host, TailscaleSession.isRemote(host));
        }
        for (String host : new String[]{"localhost", "192.168.1.1", "10.0.0.1", "172.16.2.3",
                "100.63.0.1", "100.128.0.1", "100.64.1.256", "mac.ts.net.example.com"}) {
            assertFalse(host, TailscaleSession.isRemote(host));
        }
    }
}
