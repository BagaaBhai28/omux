package app.omux.android;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.SystemClock;

/** Optional control of the installed Tailscale app through its automation actions. */
public final class TailscaleSession {
    private static final String PACKAGE = "com.tailscale.ipn";
    private static final String PREF = "follow-omnix";
    private static final long CONNECT_COOLDOWN_MS = 5_000;
    private static long lastConnectRequest = -CONNECT_COOLDOWN_MS;

    static boolean isRemote(String host) {
        String name = host.toLowerCase(java.util.Locale.ROOT);
        if (name.endsWith(".ts.net")) return true;
        String[] parts = name.split("\\.");
        if (parts.length != 4 || !parts[0].equals("100")) return false;
        for (String part : parts) {
            if (!part.matches("[0-9]{1,3}") || Integer.parseInt(part) > 255) return false;
        }
        int range = Integer.parseInt(parts[1]);
        return range >= 64 && range <= 127;
    }

    static boolean enabled(Context context) {
        return context.getSharedPreferences("tailscale", Context.MODE_PRIVATE).getBoolean(PREF, false);
    }

    static void setEnabled(Activity activity, boolean enabled) {
        activity.getSharedPreferences("tailscale", Context.MODE_PRIVATE).edit().putBoolean(PREF, enabled).apply();
    }

    // Called on the terminal connection worker, never on app launch.
    static void prepare(Context context, Pairing pairing) {
        if (!enabled(context) || !isRemote(pairing.host())) return;
        long now = SystemClock.elapsedRealtime();
        if (now - lastConnectRequest < CONNECT_COOLDOWN_MS || hasActiveVPN(context)) return;
        Intent command = new Intent(PACKAGE + ".CONNECT_VPN").setPackage(PACKAGE);
        if (context.getPackageManager().queryBroadcastReceivers(command, 0).isEmpty()) return;
        lastConnectRequest = now;
        try {
            context.sendBroadcast(command);
            for (int i = 0; i < 20 && !hasActiveVPN(context); i++) Thread.sleep(200);
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
        } catch (SecurityException denied) {
            // Manual connection remains available through Open Tailscale.
        }
    }

    private static boolean hasActiveVPN(Context context) {
        ConnectivityManager manager = context.getSystemService(ConnectivityManager.class);
        if (manager == null) return true;
        for (Network network : manager.getAllNetworks()) {
            NetworkCapabilities capabilities = manager.getNetworkCapabilities(network);
            if (capabilities != null && capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return true;
        }
        // A per-app VPN can be active even when it excludes Omnix.
        try {
            var interfaces = java.net.NetworkInterface.getNetworkInterfaces();
            while (interfaces != null && interfaces.hasMoreElements()) {
                var network = interfaces.nextElement();
                if (network.isUp() && (network.getName().startsWith("tun") || network.getName().startsWith("wg"))) {
                    return true;
                }
            }
        } catch (java.net.SocketException ignored) {
            return true;
        }
        return false;
    }
}
