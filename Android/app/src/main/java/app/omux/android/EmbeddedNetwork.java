package app.omux.android;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.net.Uri;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;

/** Explicit, activity-scoped Omux transport. Never changes the system VPN. */
final class EmbeddedNetwork {
    private final Activity activity;
    private final Runnable refresh;
    private final File executable;
    private volatile boolean running;
    private volatile Route route;
    private Process process;
    private Uri login;
    private int generation;
    private String status = "Connect just Omux without starting the device VPN.";

    EmbeddedNetwork(Activity activity, Runnable refresh) {
        this.activity = activity;
        this.refresh = refresh;
        executable = new File(activity.getApplicationInfo().nativeLibraryDir, "libomuxnet.so");
    }

    boolean available() { return executable.canExecute(); }
    boolean running() { return running; }
    String status() { return status; }
    boolean needsLogin() { return login != null; }

    void signIn() {
        if (login == null) return;
        try { activity.startActivity(new Intent(Intent.ACTION_VIEW, login)); }
        catch (android.content.ActivityNotFoundException ignored) {
            status = "Install a browser to sign in.";
            refresh.run();
        }
    }

    void confirm() {
        new AlertDialog.Builder(activity).setTitle("Connect Omux to Tailscale?")
            .setMessage("This adds omux-phone to your private network and saves its identity on this phone. Only Omux uses this connection. Stop it in Account or by closing Omux.")
            .setNegativeButton("Cancel", null)
            .setPositiveButton("Connect", (dialog, which) -> start()).show();
    }

    private void start() {
        if (running || activity.isDestroyed()) return;
        running = true;
        status = "Connecting…";
        int current = ++generation;
        refresh.run();
        File home = activity.getNoBackupFilesDir();
        new Thread(() -> {
            Process child = null;
            try {
                ProcessBuilder builder = new ProcessBuilder(executable.getPath());
                builder.environment().clear();
                builder.environment().put("HOME", home.getPath());
                builder.environment().put("TMPDIR", home.getPath());
                builder.environment().put("PATH", "/system/bin");
                builder.redirectError(new File("/dev/null"));
                child = builder.start();
                Process started = child;
                activity.runOnUiThread(() -> {
                    if (current == generation) process = started;
                    else started.destroy();
                });
                try (BufferedReader lines = new BufferedReader(new InputStreamReader(
                        child.getInputStream(), StandardCharsets.UTF_8))) {
                    String line;
                    while ((line = lines.readLine()) != null) {
                        String message = line;
                        activity.runOnUiThread(() -> {
                            if (current == generation) receive(message);
                        });
                    }
                }
            } catch (IOException | SecurityException ignored) {
                // Never log the sign-in URL or bridge key.
            } finally {
                if (child != null) child.destroy();
                activity.runOnUiThread(() -> {
                    if (current != generation) return;
                    stop();
                    status = "Connection ended. Check your network and reconnect.";
                    refresh.run();
                });
            }
        }, "Omux private network").start();
    }

    private void receive(String line) {
        if (line.startsWith("login ")) {
            Uri url = Uri.parse(line.substring(6));
            if (!"https".equals(url.getScheme()) || !"login.tailscale.com".equals(url.getAuthority())) return;
            login = url;
            status = "Sign in with your Mac’s Tailscale account.";
        } else if (line.equals("approval required")) {
            login = null;
            status = "Waiting for administrator approval";
        } else if (line.matches("bridge [0-9]{1,5} [a-f0-9]{64}")) {
            String[] fields = line.split(" ");
            byte[] key = new byte[32];
            for (int i = 0; i < key.length; i++)
                key[i] = (byte) Integer.parseInt(fields[2].substring(i * 2, i * 2 + 2), 16);
            route = new Route(Integer.parseInt(fields[1]), key);
            login = null;
            status = "Connected · Open Devices to pair your Mac.";
        }
        refresh.run();
    }

    void stop() {
        generation++;
        route = null;
        login = null;
        running = false;
        if (process != null) {
            try { process.getOutputStream().close(); } catch (IOException ignored) { process.destroy(); }
            process = null;
        }
        status = "Disconnected";
    }

    void prepare(TerminalClient client, Pairing pairing) throws IOException {
        if (TailscaleSession.isRemote(pairing.host()) && running) {
            Route selected = route;
            if (selected == null || !pairing.host().matches("[0-9.]+"))
                throw new IOException("Use the numeric Tailscale address after signing in.");
            client.embedded = selected;
        } else {
            TailscaleSession.prepare(activity, pairing);
        }
    }

    record Route(int port, byte[] key) {
        void connect(Socket socket, Pairing pairing, int timeout) throws IOException {
            socket.connect(new InetSocketAddress("127.0.0.1", port), timeout);
            socket.setSoTimeout(timeout);
            DataOutputStream out = new DataOutputStream(socket.getOutputStream());
            out.write(key);
            out.write(InetAddress.getByName(pairing.host()).getAddress());
            out.writeShort(pairing.port());
            out.flush();
            if (socket.getInputStream().read() != 1) throw new IOException("Private route unavailable");
        }
    }
}
