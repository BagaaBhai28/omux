package app.omux.android;

import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.text.TextUtils;
import android.text.Editable;
import android.text.TextWatcher;
import android.view.Gravity;
import android.view.View;
import android.view.WindowInsets;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupMenu;
import android.widget.Switch;
import android.widget.ScrollView;
import android.widget.TextView;

import androidx.activity.ComponentActivity;
import androidx.activity.OnBackPressedCallback;
import androidx.activity.result.ActivityResultLauncher;
import androidx.activity.result.contract.ActivityResultContracts;
import androidx.core.content.FileProvider;

import com.google.zxing.client.android.Intents;
import com.journeyapps.barcodescanner.ScanContract;
import com.journeyapps.barcodescanner.ScanIntentResult;
import com.journeyapps.barcodescanner.ScanOptions;

import org.json.JSONException;

import java.io.IOException;
import java.io.File;
import java.net.SocketTimeoutException;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class MainActivity extends ComponentActivity {
    private static final int BACKGROUND = 0xff111111;
    private static final int SURFACE = 0xff242424;
    private static final int PRIMARY = 0xfff4f4f4;
    private static final int SECONDARY = 0xffb9b9b9;
    private static final int RULE = 0xff3b3b3b;

    private enum Panel { DEVICES, ADD_DEVICE, ACCOUNT, TERMINAL_PREFERENCES }
    private Panel panel = Panel.DEVICES;
    private int terminalTextSize = 14;
    private boolean followOutput = true;
    private String terminalQuery = "";

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final ExecutorService network = Executors.newSingleThreadExecutor();
    private final ExecutorService updateNetwork = Executors.newSingleThreadExecutor();
    private boolean checkingForUpdates;
    private File pendingUpdate;
    private final ActivityResultLauncher<Intent> updatePermission = registerForActivityResult(
            new ActivityResultContracts.StartActivityForResult(), result -> {
                if (pendingUpdate == null) return;
                if (getPackageManager().canRequestPackageInstalls()) openUpdateInstaller();
                else {
                    pendingUpdate.delete();
                    pendingUpdate = null;
                }
            });
    private final Runnable refresh = this::refresh;
    private final Runnable discover = this::discoverDevices;
    private final OnBackPressedCallback back = new OnBackPressedCallback(false) {
        @Override
        public void handleOnBackPressed() {
            if (panel == Panel.TERMINAL_PREFERENCES) {
                showAccount();
            } else if (panel != Panel.DEVICES) {
                if (connected) showTerminals();
                else showPairing();
            } else if (connected) goBackToTerminals();
            else disconnect(null);
        }
    };
    private final ActivityResultLauncher<ScanOptions> scanner =
            registerForActivityResult(new ScanContract(), this::handleScan);
    private PairingStore store;
    private OmnixAccount account;
    private OmnixAccount.Session accountSession;
    private List<OmnixAccount.Mac> macs = Collections.emptyList();
    private boolean accountConnecting;
    private boolean checkingAccount;
    private boolean verifyingAccount;
    private String accountError;
    private EmbeddedNetwork embedded;
    private TerminalClient client;
    private boolean connected;
    private boolean active;
    private boolean refreshing;
    private boolean sending;
    private boolean remembered;
    private String pairingLink;
    private String currentId;
    private final TerminalDrafts drafts = new TerminalDrafts();
    private String connectionError;
    private List<TerminalClient.Terminal> terminals = Collections.emptyList();

    private LinearLayout content;
    private EditText linkField;
    private EditText input;
    private TextView title;
    private TextView status;
    private TextView output;
    private ScrollView outputScroll;
    private Button send;
    private String pairingCode;
    private LinearLayout keys;
    private Button queuedQuestions;
    private volatile String unlockedGrant;
    private android.os.CancellationSignal verifying;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        embedded = new EmbeddedNetwork(this, () -> {
            if (!isFinishing() && !isDestroyed() && panel == Panel.ACCOUNT) showAccount();
        });
        getOnBackPressedDispatcher().addCallback(this, back);
        if (Build.VERSION.SDK_INT >= 30) getWindow().setDecorFitsSystemWindows(false);
        store = new PairingStore(this);
        var preferences = getSharedPreferences("omux-display", MODE_PRIVATE);
        terminalTextSize = Math.max(11, Math.min(22, preferences.getInt("font", 14)));
        followOutput = preferences.getBoolean("followOutput", true);
        pairingLink = store.load();
        remembered = !pairingLink.isEmpty();
        try {
            account = new OmnixAccount(this);
            accountSession = account.restore();
        } catch (IOException | JSONException error) {
            accountError = "Omnix sign-in is unavailable.";
        }
        if (state != null && state.getBoolean("guestConnected") && !pairingLink.isEmpty()) {
            currentId = state.getString("terminal");
            connect();
        } else {
            showPairing();
        }
        handleAuthCallback(getIntent());
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        handleAuthCallback(intent);
    }

    @Override
    protected void onSaveInstanceState(Bundle state) {
        super.onSaveInstanceState(state);
        state.putBoolean("guestConnected", connected);
        state.putString("terminal", currentId);
    }

    @Override
    protected void onStart() {
        super.onStart();
        active = true;
        if (connected) scheduleRefresh(0);
        else {
            scheduleDiscovery(0);
        }
    }

    @Override
    protected void onStop() {
        active = false;
        unlockedGrant = null;
        if (verifying != null) verifying.cancel();
        verifying = null;
        handler.removeCallbacks(refresh);
        handler.removeCallbacks(discover);
        super.onStop();
    }

    @Override
    protected void onDestroy() {
        if (client != null) client.close();
        client = null;
        drafts.clear();
        input = null;
        handler.removeCallbacksAndMessages(null);
        network.shutdownNow();
        updateNetwork.shutdownNow();
        if (embedded != null) embedded.stop();
        super.onDestroy();
    }

    private void goBackToTerminals() {
        currentId = null;
        showTerminals();
    }

    private void showPairing() {
        panel = Panel.DEVICES;
        page("omux", "Account", this::showAccount);
        LinearLayout form = scrollingContent();
        pageHeading(form, "Devices", "Connect to a Mac or add another device.");
        if (client != null && pairingCode != null) {
            place(form, label("Enter this code in Mobile Access on your Mac: " + pairingCode, 19, SECONDARY), 12);
        }
        if (client != null) {
            place(form, label("Connecting…", 15, SECONDARY), 24);
            place(form, button("Cancel", false, () -> disconnect(null)), 8);
        } else if (accountSession == null) {
            LinearLayout signIn = insetGroup();
            signIn.addView(heading("Your Macs", 19));
            place(signIn, label("Sign in with the same Omnix account you use on your Mac.", 15, SECONDARY), 6);
            Button button = button(accountConnecting ? "Signing in…" : "Sign in with Omnix", true, this::signIn);
            button.setEnabled(account != null && !accountConnecting);
            place(signIn, button, 18);
            place(form, signIn, 24);
        } else {
            place(form, heading("Your Macs", 19), 24);
            if (macs.isEmpty()) {
                place(form, label("Open omux on a Mac signed in to this account.", 15, SECONDARY), 8);
                place(form, button("Refresh devices", false, this::discoverDevices), 12);
            }
            for (OmnixAccount.Mac mac : macs) {
                place(form, deviceRow(mac.name(), "Ready to pair", this::showAddDevice), 8);
            }
        }
        if (client == null && remembered && !pairingLink.isEmpty()) {
            place(form, deviceRow("Saved device", "QR or pairing link", this::connect), 16);
        }
        if (accountError != null) place(form, label(accountError, 14, SECONDARY), 12);
        if (connectionError != null) place(form, label(connectionError, 14, SECONDARY), 12);
        Button add = button("Add Device", false, this::showAddDevice);
        add.setEnabled(client == null);
        place(form, add, 18);
        linkField = null;
    }

    private void showAddDevice() {
        panel = Panel.ADD_DEVICE;
        page("Devices", "Back", this::showPairing);
        LinearLayout form = scrollingContent();
        pageHeading(form, "Add Device", "Open Mobile Access on the Mac you want to connect to.");
        place(form, button("Scan QR code", true, this::scan), 24);
        place(form, heading("Pairing link", 18), 26);

        linkField = field("Pairing link", true);
        linkField.setText(pairingLink);
        linkField.setFilters(new android.text.InputFilter[] {new android.text.InputFilter.LengthFilter(1024)});
        linkField.setImeOptions(EditorInfo.IME_ACTION_GO);
        linkField.setOnEditorActionListener((view, action, event) -> {
            if (action != EditorInfo.IME_ACTION_GO) return false;
            connectFromField();
            return true;
        });
        place(form, linkField, 16);

        if (client == null) {
            LinearLayout actions = new LinearLayout(this);
            actions.addView(button("Paste link", false, this::pasteLink), new LinearLayout.LayoutParams(0, -2, 1));
            LinearLayout.LayoutParams connect = new LinearLayout.LayoutParams(0, -2, 1);
            connect.leftMargin = dp(8);
            actions.addView(button("Connect", false, this::connectFromField), connect);
            place(form, actions, 8);
            if (remembered) {
                place(form, button("Forget Mac", false, () -> {
                    if (!store.forget()) {
                        connectionError = "Couldn’t remove the saved Mac.";
                        showAddDevice();
                        return;
                    }
                    remembered = false;
                    pairingLink = "";
                    connectionError = null;
                    showAddDevice();
                }), 8);
            }
        } else {
            linkField.setEnabled(false);
            place(form, button("Cancel", false, () -> disconnect(null)), 8);
        }

        status = label(client != null ? "Connecting…" : connectionError, 14, SECONDARY);
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        place(form, status, 12);
        content.setFocusableInTouchMode(true);
        content.requestFocus();
    }

    private void scan() {
        if (client != null) return;
        scanner.launch(new ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                .setPrompt("Scan the QR code from omux on your Mac").setBeepEnabled(false));
    }

    private void handleScan(ScanIntentResult result) {
        if (result.getContents() != null) {
            pairingLink = result.getContents().trim();
            connect();
        } else if (result.getOriginalIntent() != null && result.getOriginalIntent()
                .getBooleanExtra(Intents.Scan.MISSING_CAMERA_PERMISSION, false)) {
            status.setText("Allow camera access to scan, or paste the pairing link.");
        }
    }

    private void pasteLink() {
        ClipboardManager clipboard = getSystemService(ClipboardManager.class);
        ClipData clip = clipboard.getPrimaryClip();
        CharSequence value = clip == null || clip.getItemCount() == 0 ? null : clip.getItemAt(0).getText();
        if (value == null) {
            status.setText("Copy the pairing link from omux on your Mac first.");
        } else {
            linkField.setText(value.toString().trim());
            status.setText("");
        }
    }

    private void connectFromField() {
        pairingLink = linkField.getText().toString().trim();
        getSystemService(InputMethodManager.class).hideSoftInputFromWindow(linkField.getWindowToken(), 0);
        connect();
    }

    private void connect() {
        if (client != null || accountConnecting) return;
        Pairing pairing;
        try {
            pairing = Pairing.parse(pairingLink);
        } catch (IllegalArgumentException error) {
            connectionError = "Use the pairing invitation shown in Mobile Access on your Mac.";
            showPairing();
            return;
        }
        connectionError = null;
        pairingCode = null;
        TerminalClient attempt = new TerminalClient();
        client = attempt;
        showPairing();
        network.execute(() -> {
            try {
                embedded.prepare(attempt, pairing);
                Pairing credential = attempt.connect(pairing, code -> runOnUiThread(() -> {
                    if (client != attempt || isFinishing()) return;
                    pairingCode = code;
                    showPairing();
                }));
                List<TerminalClient.Terminal> list = attempt.sessions();
                runOnUiThread(() -> {
                    if (client != attempt) return;
                    pairingLink = credential.link();
                    if (store.save(pairingLink)) {
                        remembered = true;
                    } else {
                        android.widget.Toast.makeText(this, "This pairing could not be saved.", android.widget.Toast.LENGTH_LONG).show();
                    }
                    pairingCode = null;
                    terminals = list;
                    connected = true;
                    if (selectedTerminal() == null) currentId = null;
                    if (currentId == null) showTerminals();
                    else showTerminal();
                    scheduleRefresh(0);
                });
            } catch (IOException | JSONException error) {
                attempt.close();
                runOnUiThread(() -> {
                    if (client == attempt) {
                        disconnect("Couldn’t connect. Check the network and create a new invitation in Mobile Access.");
                    }
                });
            }
        });
    }

    private void showAccount() {
        panel = Panel.ACCOUNT;
        page("omux", "Back", connected ? this::showTerminals : this::showPairing);
        LinearLayout form = scrollingContent();
        pageHeading(form, "Account", "Manage your Omnix sign-in and remote access.");
        if (accountSession == null) {
            Button button = button(accountConnecting ? "Signing in…" : "Sign in with Omnix", true, this::signIn);
            button.setEnabled(!accountConnecting && client == null && account != null);
            place(form, button, 24);
        } else {
            LinearLayout identity = insetGroup();
            identity.addView(heading("Omnix account", 18));
            place(identity, label(accountSession.email(), 15, SECONDARY), 6);
            if (verifyingAccount) place(identity, button("Verify account", true, this::signIn), 12);
            place(form, identity, 24);
        }
        if (accountError != null) place(form, label(accountError, 14, SECONDARY), 12);
        place(form, heading("Remote access", 18), 24);
        if (embedded.available()) {
            place(form, label(embedded.status(), 14, SECONDARY), 8);
            if (embedded.needsLogin()) {
                place(form, button("Sign in to Tailscale", true, embedded::signIn), 8);
            }
            if (embedded.running()) {
                place(form, button("Disconnect built-in Tailscale", false, () -> {
                    boolean usingBridge = client != null && client.embedded != null;
                    embedded.stop();
                    if (usingBridge) disconnect(null);
                    showAccount();
                }), 8);
            } else {
                place(form, button("Connect built-in Tailscale", false, embedded::confirm), 8);
            }
        }
        if (!embedded.running()) {
            place(form, button("Open Tailscale", false, this::openTailscale), 8);
            Switch followTailscale = new Switch(this);
            followTailscale.setText("Connect Tailscale for remote Macs");
            followTailscale.setMinHeight(dp(48));
            followTailscale.setChecked(TailscaleSession.enabled(this));
            followTailscale.setOnCheckedChangeListener((button, checked) -> TailscaleSession.setEnabled(this, checked));
            place(form, followTailscale, 12);
            place(form, label("Only remote addresses start Tailscale. Android shows VPN status. Open Tailscale to disconnect when finished.",
                    14, SECONDARY), 4);
        }
        place(form, button("Terminal preferences", false, this::showTerminalPreferences), 8);
        place(form, button("Check for updates", false, this::checkForAppUpdates), 8);
        if (accountSession != null) {
            Button signOut = button("Sign out", false, this::signOut);
            signOut.setEnabled(!accountConnecting);
            place(form, signOut, 24);
        }
    }

    private void checkForAppUpdates() {
        if (checkingForUpdates) return;
        checkingForUpdates = true;
        updateNetwork.execute(() -> {
            try {
                String version = getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
                AppUpdates.Update update = AppUpdates.latest(version);
                runOnUiThread(() -> {
                    checkingForUpdates = false;
                    if (isFinishing() || isDestroyed()) return;
                    if (update == null) {
                        updateMessage("No Android update is available.");
                        return;
                    }
                    new AlertDialog.Builder(this).setTitle("Omux " + update.version() + " is available")
                            .setMessage("Download the verified update and install it with Android’s package installer.")
                            .setNegativeButton("Later", null)
                            .setPositiveButton("Download and install", (dialog, which) -> downloadAppUpdate(update))
                            .show();
                });
            } catch (Exception error) {
                runOnUiThread(() -> {
                    checkingForUpdates = false;
                    updateMessage("Couldn’t check for updates. Try again when you’re online.");
                });
            }
        });
    }

    private void downloadAppUpdate(AppUpdates.Update update) {
        if (checkingForUpdates) return;
        checkingForUpdates = true;
        android.widget.Toast.makeText(this, "Downloading Omux…", android.widget.Toast.LENGTH_SHORT).show();
        updateNetwork.execute(() -> {
            try {
                File file = AppUpdates.download(getApplicationContext(), update);
                runOnUiThread(() -> {
                    checkingForUpdates = false;
                    if (isFinishing() || isDestroyed()) {
                        file.delete();
                        return;
                    }
                    if (pendingUpdate != null) pendingUpdate.delete();
                    pendingUpdate = file;
                    if (getPackageManager().canRequestPackageInstalls()) {
                        openUpdateInstaller();
                    } else {
                        new AlertDialog.Builder(this).setTitle("Allow Omux updates")
                                .setMessage("Android requires permission for Omux to open the package installer.")
                                .setNegativeButton("Cancel", (dialog, which) -> discardPendingUpdate())
                                .setOnCancelListener(dialog -> discardPendingUpdate())
                                .setPositiveButton("Open Android settings", (dialog, which) -> {
                                    Intent settings = new Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                            Uri.fromParts("package", getPackageName(), null));
                                    try { updatePermission.launch(settings); }
                                    catch (android.content.ActivityNotFoundException error) {
                                        discardPendingUpdate();
                                        updateMessage("Android’s app installation settings are unavailable.");
                                    }
                                }).show();
                    }
                });
            } catch (Exception error) {
                runOnUiThread(() -> {
                    checkingForUpdates = false;
                    updateMessage("Couldn’t verify or download this update. It must match this app’s signing key.");
                });
            }
        });
    }

    private void openUpdateInstaller() {
        Uri uri = FileProvider.getUriForFile(this, getPackageName() + ".updates", pendingUpdate);
        Intent install = new Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        try { startActivity(install); }
        catch (android.content.ActivityNotFoundException error) {
            discardPendingUpdate();
            updateMessage("Android’s package installer is unavailable.");
        }
    }

    private void discardPendingUpdate() {
        if (pendingUpdate != null) pendingUpdate.delete();
        pendingUpdate = null;
    }

    private void updateMessage(String message) {
        if (isFinishing() || isDestroyed()) return;
        new AlertDialog.Builder(this).setTitle("Omux updates").setMessage(message)
                .setPositiveButton("OK", null).show();
    }

    private void showTerminalPreferences() {
        panel = Panel.TERMINAL_PREFERENCES;
        page("Account", "Back", this::showAccount);
        LinearLayout form = scrollingContent();
        pageHeading(form, "Terminal preferences", null);
        TextView size = heading("Text size · " + terminalTextSize + " sp", 18);
        place(form, size, 24);
        LinearLayout controls = new LinearLayout(this);
        controls.addView(button("Smaller", false, () -> setTerminalTextSize(terminalTextSize - 1, size)),
                new LinearLayout.LayoutParams(0, -2, 1));
        LinearLayout.LayoutParams larger = new LinearLayout.LayoutParams(0, -2, 1);
        larger.leftMargin = dp(8);
        controls.addView(button("Larger", false, () -> setTerminalTextSize(terminalTextSize + 1, size)), larger);
        place(form, controls, 8);
        Switch follow = new Switch(this);
        follow.setText("Follow new output");
        follow.setMinHeight(dp(48));
        follow.setChecked(followOutput);
        follow.setOnCheckedChangeListener((button, checked) -> {
            followOutput = checked;
            getSharedPreferences("omux-display", MODE_PRIVATE).edit().putBoolean("followOutput", checked).apply();
        });
        place(form, follow, 24);
    }

    private void setTerminalTextSize(int value, TextView size) {
        terminalTextSize = Math.max(11, Math.min(22, value));
        getSharedPreferences("omux-display", MODE_PRIVATE).edit().putInt("font", terminalTextSize).apply();
        if (size != null) size.setText("Text size · " + terminalTextSize + " sp");
        else if (output != null) output.setTextSize(terminalTextSize);
    }

    private void openTailscale() {
        Intent intent = getPackageManager().getLaunchIntentForPackage("com.tailscale.ipn");
        if (intent == null) {
            intent = new Intent(Intent.ACTION_VIEW, Uri.parse("https://tailscale.com/download/android"));
        }
        try {
            startActivity(intent);
        } catch (android.content.ActivityNotFoundException error) {
            accountError = "Open the Play Store to install Tailscale.";
            showPairing();
        }
    }

    private void signIn() {
        if (account == null || accountConnecting) return;
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, account.begin()));
        } catch (IOException | JSONException | android.content.ActivityNotFoundException error) {
            accountError = "Couldn’t open Omnix sign-in.";
            showPairing();
        }
    }

    private void handleAuthCallback(Intent intent) {
        Uri callback = intent.getData();
        if (account == null || callback == null || accountConnecting
                || !account.accepts(callback)) return;
        intent.setData(null);
        if (client != null) disconnect(null);
        accountConnecting = true;
        accountError = null;
        showPairing();
        network.execute(() -> {
            try {
                OmnixAccount.Session session = account.finish(callback);
                account.save(session);
                runOnUiThread(() -> {
                    if (isDestroyed()) return;
                    accountSession = session;
                    accountConnecting = false;
                    verifyingAccount = false;
                    macs = Collections.emptyList();
                    showPairing();
                    scheduleDiscovery(0);
                });
            } catch (IOException | JSONException error) {
                runOnUiThread(() -> {
                    if (isDestroyed()) return;
                    accountConnecting = false;
                    accountError = "Couldn’t complete Omnix sign-in. Try again.";
                    showPairing();
                    scheduleDiscovery(8000);
                });
            }
        });
    }

    private void signOut() {
        OmnixAccount.Session session = accountSession;
        if (session == null || accountConnecting) return;
        embedded.stop();
        try {
            account.forget();
        } catch (IOException error) {
            accountError = error.getMessage();
            showPairing();
            return;
        }
        accountSession = null;
        macs = Collections.emptyList();
        accountError = null;
        verifyingAccount = false;
        store.forget();
        pairingLink = "";
        remembered = false;
        disconnect(null);
        network.execute(() -> {
            try { account.revoke(session); } catch (IOException ignored) {}
        });
    }

    private void scheduleDiscovery(long delay) {
        handler.removeCallbacks(discover);
        if (active && accountSession != null && client == null && !checkingAccount && !accountConnecting) {
            handler.postDelayed(discover, delay);
        }
    }

    private void discoverDevices() {
        OmnixAccount.Session session = accountSession;
        if (session == null || !active || client != null || checkingAccount || accountConnecting) return;
        checkingAccount = true;
        network.execute(() -> {
            OmnixAccount.Session current = session;
            List<OmnixAccount.Mac> devices = null;
            String errorMessage = null;
            boolean reauthorize = false;
            try {
                if (session.expiresAt() - System.currentTimeMillis() <= 60_000) {
                    current = account.refresh(session);
                }
                devices = account.devices(current);
            } catch (OmnixAccount.ResponseError error) {
                reauthorize = error.status == 400 || error.status == 401 || error.status == 403;
                errorMessage = reauthorize ? "Account access needs to be verified again."
                        : "Couldn’t check your devices. Your sign-in is saved.";
            } catch (IOException | JSONException error) {
                errorMessage = "Couldn’t check your devices. Your sign-in is saved.";
            }
            OmnixAccount.Session updated = current;
            List<OmnixAccount.Mac> found = devices;
            String message = errorMessage;
            boolean needsSignIn = reauthorize;
            runOnUiThread(() -> {
                if (isDestroyed()) return;
                checkingAccount = false;
                if (accountSession != session || accountConnecting) {
                    scheduleDiscovery(0);
                    return;
                }
                if (updated != session) {
                    try {
                        account.save(updated);
                        accountSession = updated;
                    } catch (IOException | JSONException ignored) {
                        // The refreshed session remains valid in memory.
                        accountSession = updated;
                    }
                }
                boolean changed = !java.util.Objects.equals(accountError, message) || verifyingAccount != needsSignIn;
                accountError = message;
                verifyingAccount = needsSignIn;
                if (found != null || needsSignIn) {
                    List<OmnixAccount.Mac> expected = found == null ? Collections.emptyList() : found;
                    changed |= !macs.equals(expected);
                    macs = expected;
                }
                boolean editing = linkField != null && linkField.hasFocus();
                if (active && !editing && client == null && panel == Panel.DEVICES && changed) showPairing();
                scheduleDiscovery(8000);
            });
        });
    }

    private void disconnect(String error) {
        handler.removeCallbacks(refresh);
        if (client != null) client.close();
        client = null;
        connected = false;
        refreshing = false;
        sending = false;
        currentId = null;
        drafts.clear();
        terminals = Collections.emptyList();
        terminalQuery = "";
        connectionError = error;
        showPairing();
        scheduleDiscovery(8000);
    }

    private void fail(TerminalClient attempt, String message) {
        runOnUiThread(() -> {
            if (client == attempt) disconnect(message);
        });
    }

    private void scheduleRefresh(long delay) {
        handler.removeCallbacks(refresh);
        if (active && connected && !refreshing) handler.postDelayed(refresh, delay);
    }

    private void refresh() {
        TerminalClient attempt = client;
        if (!active || !connected || attempt == null || refreshing) return;
        refreshing = true;
        String selectedId = currentId;
        network.execute(() -> {
            try {
                List<TerminalClient.Terminal> list = attempt.sessions();
                String snapshot = null;
                if (selectedId != null && list.stream().anyMatch(item -> selectedId.equals(item.id()))) {
                    try {
                        snapshot = attempt.screen(selectedId);
                    } catch (TerminalClient.Rejected ignored) {
                        // The terminal closed between the two requests.
                    }
                }
                String screen = snapshot;
                runOnUiThread(() -> {
                    if (client != attempt) return;
                    boolean changed = !terminals.equals(list);
                    terminals = list;
                    refreshing = false;
                    if (currentId == null && changed && panel == Panel.DEVICES) showTerminals();
                    if (currentId != null && currentId.equals(selectedId)) updateTerminal(screen);
                    scheduleRefresh(java.util.Objects.equals(currentId, selectedId) ? 750 : 0);
                });
            } catch (IOException | JSONException error) {
                fail(attempt, error instanceof SocketTimeoutException
                        ? "The Mac didn’t respond. Check the network, then reconnect."
                        : "Connection closed. Check Mobile Access on your Mac, then reconnect.");
            }
        });
    }

    private void showTerminals() {
        panel = Panel.DEVICES;
        page("omux", "Devices", () -> disconnect(null));
        LinearLayout list = scrollingContent();
        pageHeading(list, "Terminals", terminals.size() == 1 ? "1 terminal on your Mac" : terminals.size() + " terminals on your Mac");
        place(list, button("Account & Preferences", false, this::showAccount), 16);
        LinearLayout results = column();
        if (terminals.size() > 1) {
            EditText search = field("Find a terminal", false);
            search.setText(terminalQuery);
            search.addTextChangedListener(new TextWatcher() {
                @Override public void beforeTextChanged(CharSequence text, int start, int count, int after) {}
                @Override public void onTextChanged(CharSequence text, int start, int before, int count) {
                    terminalQuery = text.toString();
                    populateTerminals(results);
                }
                @Override public void afterTextChanged(Editable value) {}
            });
            place(list, search, 16);
        } else {
            terminalQuery = "";
        }
        place(list, results, 8);
        populateTerminals(results);
        content.setFocusableInTouchMode(true);
        content.requestFocus();
    }

    private void populateTerminals(LinearLayout list) {
        list.removeAllViews();
        if (terminals.isEmpty()) {
            TextView empty = label("Open a terminal in omux on your Mac.", 16, SECONDARY);
            place(list, empty, 24);
        }
        String query = terminalQuery.trim().toLowerCase(java.util.Locale.ROOT);
        for (TerminalClient.Terminal item : terminals) {
            if (!item.title().toLowerCase(java.util.Locale.ROOT).contains(query)
                    && !item.directory().toLowerCase(java.util.Locale.ROOT).contains(query)) continue;
            LinearLayout row = column();
            row.setPadding(dp(16), dp(14), dp(16), dp(14));
            row.setBackground(background(SURFACE, 12, true));
            row.setFocusable(true);
            row.setOnClickListener(view -> {
                currentId = item.id();
                showTerminal();
                scheduleRefresh(0);
            });
            TextView name = label(item.title(), 17, PRIMARY);
            name.setMaxLines(1);
            name.setEllipsize(TextUtils.TruncateAt.END);
            name.setTypeface(null, Typeface.BOLD);
            row.addView(name);
            TextView directory = label(item.directory(), 13, SECONDARY);
            directory.setMaxLines(1);
            directory.setEllipsize(TextUtils.TruncateAt.MIDDLE);
            directory.setTypeface(Typeface.MONOSPACE);
            place(row, directory, 4);
            place(row, label(item.running() ? "Running" : "Exited", 12, SECONDARY), 6);
            place(list, row, 10);
        }
        if (list.getChildCount() == 0) {
            place(list, label("No matching terminals.", 15, SECONDARY), 16);
        }
    }

    private void showTerminal() {
        TerminalClient.Terminal terminal = selectedTerminal();
        panel = Panel.DEVICES;
        page(terminal == null ? "Terminal" : terminal.title(), "Back", this::goBackToTerminals);
        LinearLayout context = new LinearLayout(this);
        context.setGravity(Gravity.CENTER_VERTICAL);
        context.setPadding(dp(14), 0, dp(12), 0);
        TextView path = label(terminal == null ? "" : terminal.directory(), 12, SECONDARY);
        path.setTypeface(Typeface.MONOSPACE);
        path.setMaxLines(1);
        path.setEllipsize(TextUtils.TruncateAt.MIDDLE);
        context.addView(path, new LinearLayout.LayoutParams(0, -2, 1));
        Button options = button("Options", false, () -> {});
        options.setOnClickListener(this::showTerminalOptions);
        context.addView(options);
        content.addView(context);
        divider(content);

        outputScroll = new ScrollView(this);
        outputScroll.setFillViewport(true);
        outputScroll.setBackgroundColor(Color.BLACK);
        content.addView(outputScroll, new LinearLayout.LayoutParams(-1, 0, 1));
        HorizontalScrollView horizontal = new HorizontalScrollView(this);
        outputScroll.addView(horizontal);
        output = label("Loading terminal…", terminalTextSize, PRIMARY);
        output.setTypeface(Typeface.MONOSPACE);
        output.setTextIsSelectable(true);
        output.setHorizontallyScrolling(true);
        output.setPadding(dp(16), dp(16), dp(16), dp(16));
        horizontal.addView(output);

        divider(content);
        LinearLayout composer = column();
        composer.setPadding(dp(12), dp(8), dp(12), dp(12));
        content.addView(composer);
        status = label("", 13, SECONDARY);
        status.setVisibility(View.GONE);
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        composer.addView(status);
        HorizontalScrollView toolbar = new HorizontalScrollView(this);
        toolbar.setHorizontalScrollBarEnabled(false);
        keys = new LinearLayout(this);
        toolbar.addView(keys);
        queuedQuestions = button("Queued questions", false, () -> submit("\u001b[1;2D", null));
        keys.addView(queuedQuestions);
        key("Return", "\r");
        key("Ctrl-C", "\u0003");
        key("Esc", "\u001b");
        key("Up", "\u001b[A");
        key("Down", "\u001b[B");
        key("Tab", "\t");
        key("Left", "\u001b[D");
        key("Right", "\u001b[C");
        key("Ctrl-L", "\u000c");
        composer.addView(toolbar);

        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER_VERTICAL);
        input = field("Command or reply", false);
        input.setSaveEnabled(false);
        String terminalId = currentId;
        TerminalClient composerClient = client;
        EditText composerInput = input;
        if (terminalId != null) {
            TerminalDrafts.Draft draft = drafts.get(terminalId);
            if (draft != null) {
                input.setText(draft.text);
                input.setSelection(input.length());
            }
            input.addTextChangedListener(new TextWatcher() {
                @Override public void beforeTextChanged(CharSequence text, int start, int count, int after) {}
                @Override public void onTextChanged(CharSequence text, int start, int before, int count) {
                    if (client == composerClient && input == composerInput && terminalId.equals(currentId)) {
                        drafts.update(terminalId, text.toString());
                    }
                }
                @Override public void afterTextChanged(Editable text) {}
            });
        }
        input.setImeOptions(EditorInfo.IME_ACTION_SEND | EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING);
        input.setOnEditorActionListener((view, action, event) -> {
            if (action != EditorInfo.IME_ACTION_SEND) return false;
            sendCommand();
            return true;
        });
        row.addView(input, new LinearLayout.LayoutParams(0, -2, 1));
        send = button("Send", true, this::sendCommand);
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-2, -2);
        params.leftMargin = dp(8);
        row.addView(send, params);
        place(composer, row, 8);
        content.setFocusableInTouchMode(true);
        content.requestFocus();
        updateTerminal(null);
    }

    private void updateTerminal(String screen) {
        TerminalClient.Terminal terminal = selectedTerminal();
        if (terminal == null) {
            output.setText("Terminal closed.");
        } else if (requiresMac(terminal)) {
            output.setText("Review this permission or sign-in request on your Mac.");
        } else {
            title.setText(terminal.title());
            if (screen != null && !TextUtils.equals(output.getText(), screen)) {
                boolean follow = followOutput && !outputScroll.canScrollVertically(1);
                output.setText(screen);
                if (follow) outputScroll.post(() -> outputScroll.smoothScrollTo(0, output.getHeight()));
            }
        }
        boolean running = terminal != null && terminal.running();
        if (!running) showInputStatus(terminal == null ? "This terminal is no longer available." : "Shell exited.");
        else if (client != null && client.isViewOnly()) showInputStatus("View-only access");
        else if (requiresMac(terminal)) showInputStatus("This request requires your Mac.");
        boolean writable = running && client != null && !client.isViewOnly() && !requiresMac(terminal);
        boolean question = terminal != null && "question".equals(terminal.codexAction());
        queuedQuestions.setVisibility(question ? View.VISIBLE : View.GONE);
        send.setText(question ? "Type" : "Send");
        send.setEnabled(writable && !sending);
        input.setEnabled(writable);
        for (int index = 0; index < keys.getChildCount(); index++) {
            keys.getChildAt(index).setEnabled(writable && !sending);
        }
    }

    private static boolean requiresMac(TerminalClient.Terminal terminal) {
        return terminal != null && (terminal.requiresMacReview()
                || "permission".equals(terminal.codexAction()) || "auth".equals(terminal.codexAction()));
    }

    private void showInputStatus(String message) {
        status.setText(message);
        status.setVisibility(message == null ? View.GONE : View.VISIBLE);
    }

    private void key(String name, String value) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-2, -2);
        params.rightMargin = dp(6);
        keys.addView(button(name, false, () -> submit(value, null)), params);
    }

    private void sendCommand() {
        TerminalDrafts.Draft draft = drafts.get(currentId);
        TerminalClient.Terminal terminal = selectedTerminal();
        boolean question = terminal != null && "question".equals(terminal.codexAction());
        if (draft != null) submit(question ? draft.text : draft.text + "\r", draft);
    }

    private void unlockQuestion(TerminalClient attempt, String grant) {
        if (!active || verifying != null) return;
        if (Build.VERSION.SDK_INT < 30) {
            showInputStatus("End trust on the desktop to use Strict Mode.");
            return;
        }
        android.os.CancellationSignal signal = new android.os.CancellationSignal();
        verifying = signal;
        new android.hardware.biometrics.BiometricPrompt.Builder(this)
                .setTitle("Unlock trusted Codex question input")
                .setAllowedAuthenticators(android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG)
                .setNegativeButton("Cancel", getMainExecutor(), (dialog, which) -> {
                    if (verifying == signal) verifying = null;
                }).build().authenticate(signal, getMainExecutor(),
                    new android.hardware.biometrics.BiometricPrompt.AuthenticationCallback() {
                        @Override public void onAuthenticationSucceeded(
                                android.hardware.biometrics.BiometricPrompt.AuthenticationResult result) {
                            if (verifying != signal) return;
                            verifying = null;
                            if (active && client == attempt && input != null) {
                                unlockedGrant = grant;
                                showInputStatus("Unlocked. Tap again to send.");
                            }
                        }
                        @Override public void onAuthenticationError(int code, CharSequence message) {
                            if (verifying != signal) return;
                            verifying = null;
                            if (input != null) showInputStatus("Unlock failed. Retry or end trust on the desktop.");
                        }
                    });
    }

    private void submit(String value, TerminalDrafts.Draft draft) {
        TerminalClient attempt = client;
        TerminalClient.Terminal terminal = selectedTerminal();
        if (attempt == null || attempt.isViewOnly() || terminal == null || !terminal.running()
                || requiresMac(terminal) || sending || input == null) return;
        String attention = "question".equals(terminal.codexAction()) ? terminal.attention() : null;
        String grant = attention != null ? terminal.grant() : null;
        if (grant != null && !grant.equals(unlockedGrant)) {
            unlockQuestion(attempt, grant);
            return;
        }
        sending = true;
        showInputStatus(null);
        updateTerminal(null);
        network.execute(() -> {
            try {
                if (grant != null && !grant.equals(unlockedGrant)) throw new TerminalClient.Rejected("Session locked.");
                attempt.send(terminal.id(), value, attention, grant);
                runOnUiThread(() -> {
                    if (client != attempt) return;
                    sending = false;
                    boolean cleared = drafts.confirmed(terminal.id(), draft);
                    if (input != null) {
                        if (cleared && terminal.id().equals(currentId)) input.setText("");
                        updateTerminal(null);
                    }
                    scheduleRefresh(0);
                });
            } catch (TerminalClient.Rejected error) {
                runOnUiThread(() -> {
                    if (client != attempt) return;
                    sending = false;
                    if (input != null) {
                        if (terminal.id().equals(currentId)) showInputStatus(error.getMessage());
                        updateTerminal(null);
                    }
                });
            } catch (IOException | JSONException error) {
                fail(attempt, "Delivery couldn’t be confirmed. Reconnect and check the terminal before retrying.");
            }
        });
    }

    private TerminalClient.Terminal selectedTerminal() {
        for (TerminalClient.Terminal item : terminals) {
            if (item.id().equals(currentId)) return item;
        }
        return null;
    }

    private void page(String heading, String action, Runnable perform) {
        input = null;
        back.setEnabled(panel != Panel.DEVICES || (connected ? currentId != null : client != null));
        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(BACKGROUND);
        if (Build.VERSION.SDK_INT >= 30) {
            root.setOnApplyWindowInsetsListener((view, insets) -> {
                android.graphics.Insets edges = insets.getInsets(WindowInsets.Type.systemBars()
                        | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
                view.setPadding(edges.left, edges.top, edges.right, edges.bottom);
                return WindowInsets.CONSUMED;
            });
        }
        content = column();
        root.addView(content, new FrameLayout.LayoutParams(-1, -1));
        LinearLayout bar = new LinearLayout(this);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        bar.setPadding(dp(16), dp(8), dp(12), dp(8));
        title = label(heading, 20, PRIMARY);
        title.setTypeface(null, Typeface.BOLD);
        title.setMaxLines(1);
        title.setEllipsize(TextUtils.TruncateAt.END);
        if (Build.VERSION.SDK_INT >= 28) title.setAccessibilityHeading(true);
        bar.addView(title, new LinearLayout.LayoutParams(0, -2, 1));
        if (action != null) bar.addView(button(action, false, perform));
        content.addView(bar, new LinearLayout.LayoutParams(-1, -2));
        divider(content);
        setContentView(root);
        root.requestApplyInsets();
    }

    private void showTerminalOptions(View anchor) {
        PopupMenu menu = new PopupMenu(this, anchor);
        menu.getMenu().add("Copy output").setOnMenuItemClickListener(item -> {
            getSystemService(ClipboardManager.class).setPrimaryClip(ClipData.newPlainText("Terminal output", output.getText()));
            return true;
        });
        menu.getMenu().add("Jump to latest").setOnMenuItemClickListener(item -> {
            outputScroll.fullScroll(View.FOCUS_DOWN);
            return true;
        });
        menu.getMenu().add("Increase text size").setOnMenuItemClickListener(item -> {
            setTerminalTextSize(terminalTextSize + 1, null);
            return true;
        });
        menu.getMenu().add("Decrease text size").setOnMenuItemClickListener(item -> {
            setTerminalTextSize(terminalTextSize - 1, null);
            return true;
        });
        menu.show();
    }

    private LinearLayout scrollingContent() {
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        content.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
        LinearLayout inner = column();
        inner.setPadding(dp(20), dp(24), dp(20), dp(24));
        scroll.addView(inner);
        return inner;
    }

    private void pageHeading(LinearLayout container, String title, String details) {
        TextView heading = heading(title, 34);
        if (Build.VERSION.SDK_INT >= 28) heading.setAccessibilityHeading(true);
        container.addView(heading);
        if (details != null) place(container, label(details, 15, SECONDARY), 6);
    }

    private TextView heading(String text, int size) {
        TextView heading = label(text, size, PRIMARY);
        heading.setTypeface(null, Typeface.BOLD);
        return heading;
    }

    private LinearLayout insetGroup() {
        LinearLayout group = column();
        group.setPadding(dp(16), dp(16), dp(16), dp(16));
        group.setBackground(background(SURFACE, 14, false));
        return group;
    }

    private View deviceRow(String name, String detail, Runnable select) {
        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(dp(14), dp(12), dp(14), dp(12));
        row.setBackground(background(SURFACE, 12, true));
        ImageView icon = new ImageView(this);
        icon.setImageResource(R.drawable.ic_desktop);
        icon.setPadding(dp(9), dp(9), dp(9), dp(9));
        icon.setBackground(background(BACKGROUND, 8, false));
        icon.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        row.addView(icon, new LinearLayout.LayoutParams(dp(42), dp(42)));
        LinearLayout text = column();
        LinearLayout.LayoutParams textParams = new LinearLayout.LayoutParams(0, -2, 1);
        textParams.leftMargin = dp(12);
        row.addView(text, textParams);
        text.addView(heading(name, 17));
        place(text, label(detail, 13, SECONDARY), 3);
        row.setFocusable(true);
        row.setOnClickListener(view -> select.run());
        return row;
    }

    private EditText field(String hint, boolean secret) {
        EditText field = new EditText(this);
        field.setSingleLine(true);
        field.setInputType(InputType.TYPE_CLASS_TEXT | (secret ? InputType.TYPE_TEXT_VARIATION_PASSWORD
                : InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS));
        field.setHint(hint);
        field.setContentDescription(hint);
        field.setTextColor(PRIMARY);
        field.setHintTextColor(SECONDARY);
        field.setTextSize(15);
        field.setMinHeight(dp(48));
        field.setPadding(dp(12), dp(8), dp(12), dp(8));
        field.setBackground(background(SURFACE, 8, false));
        field.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);
        return field;
    }

    private Button button(String text, boolean primary, Runnable action) {
        Button button = new Button(this);
        button.setText(text);
        button.setAllCaps(false);
        button.setTextSize(14);
        button.setTextColor(new ColorStateList(new int[][] {new int[] {-android.R.attr.state_enabled}, new int[0]},
                new int[] {primary ? 0xff6b6b6b : 0xff888888, primary ? BACKGROUND : PRIMARY}));
        button.setMinWidth(0);
        button.setMinimumWidth(0);
        button.setMinHeight(dp(48));
        button.setMinimumHeight(dp(48));
        button.setPadding(dp(12), 0, dp(12), 0);
        button.setStateListAnimator(null);
        button.setBackground(background(primary ? PRIMARY : SURFACE, 8, true));
        button.setOnClickListener(view -> action.run());
        return button;
    }

    private android.graphics.drawable.Drawable background(int color, int corner, boolean interactive) {
        GradientDrawable shape = new GradientDrawable();
        shape.setColor(color);
        shape.setCornerRadius(dp(corner));
        return interactive ? new RippleDrawable(ColorStateList.valueOf(
                color == PRIMARY ? 0x22111111 : 0x33ffffff), shape, null) : shape;
    }

    private void divider(LinearLayout parent) {
        View divider = new View(this);
        divider.setBackgroundColor(RULE);
        parent.addView(divider, new LinearLayout.LayoutParams(-1, dp(1)));
    }

    private void place(LinearLayout parent, View view, int top) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-1, -2);
        params.topMargin = dp(top);
        parent.addView(view, params);
    }

    private LinearLayout column() {
        LinearLayout layout = new LinearLayout(this);
        layout.setOrientation(LinearLayout.VERTICAL);
        return layout;
    }

    private TextView label(String text, int size, int color) {
        TextView view = new TextView(this);
        view.setText(text);
        view.setTextColor(color);
        view.setTextSize(size);
        return view;
    }

    private int dp(int dp) {
        return Math.round(dp * getResources().getDisplayMetrics().density);
    }
}
