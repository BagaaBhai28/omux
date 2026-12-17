package app.omux.android;

import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;

import org.bouncycastle.asn1.x509.SubjectPublicKeyInfo;
import org.bouncycastle.tls.BasicTlsPSKIdentity;
import org.bouncycastle.tls.CipherSuite;
import org.bouncycastle.tls.PSKTlsClient;
import org.bouncycastle.tls.ProtocolVersion;
import org.bouncycastle.tls.TlsClientProtocol;
import org.bouncycastle.tls.crypto.impl.bc.BcTlsCrypto;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyPairGenerator;
import java.security.KeyStore;
import java.security.SecureRandom;
import java.security.Signature;
import java.security.spec.ECGenParameterSpec;
import java.util.Locale;
import java.util.function.Consumer;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.UUID;

final class TerminalClient implements Closeable {
    private static final int TIMEOUT_MS = 8000;
    private static final int FRAME_LIMIT = 1_048_576;
    volatile EmbeddedNetwork.Route embedded;
    private volatile Socket socket = new Socket();
    private boolean closed;
    private static final String KEY_ALIAS = "omux-device-proof-v2";
    // Network.framework supplies an empty exporter context. TLS 1.2 distinguishes it from an absent context.
    private static final byte[] EXPORTER_CONTEXT = new byte[0];
    private static final String PROOF_LABEL = "EXPORTER-omux-device-proof-v2";
    private static final String CONFIRMATION_LABEL = "EXPORTER-omux-pairing-confirmation-v2";
    private byte[] proof;
    private String pairingCode;
    private boolean viewOnly = true;
    private InputStream input;
    private OutputStream output;

    record Terminal(String id, String title, String directory, boolean running,
                    String codexAction, boolean requiresMacReview, String attention, String grant) {}

    Pairing connect(Pairing pairing) throws IOException, JSONException {
        return connect(pairing, code -> {});
    }

    Pairing connect(Pairing pairing, Consumer<String> onPairingCode) throws IOException, JSONException {
        try {
            KeyStore.PrivateKeyEntry identity = deviceIdentity();
            establish(socket, pairing);
            Pairing credential = pairing;
            if (pairing.invitation()) {
                onPairingCode.accept(pairingCode);
                socket.setSoTimeout(125_000);
                byte[] publicKey = SubjectPublicKeyInfo.getInstance(identity.getCertificate().getPublicKey().getEncoded())
                        .getPublicKeyData().getBytes();
                JSONObject reply = request("redeem", null, Base64.getEncoder().encodeToString(publicKey));
                String encoded = reply.getString("pairingKey");
                int port = reply.getInt("pairingPort");
                if (port < 1 || port > 65535 || !encoded.matches("[A-Za-z0-9+/]{43}=")) {
                    throw new IOException("Invalid pairing response.");
                }
                credential = new Pairing(pairing.host(), port, Base64.getDecoder().decode(encoded), false);
                Socket next;
                synchronized (this) {
                    if (closed) throw new IOException("Pairing was cancelled.");
                    socket.close();
                    next = new Socket();
                    socket = next;
                }
                establish(next, credential);
            }
            Signature signature = Signature.getInstance("SHA256withECDSA");
            signature.initSign(identity.getPrivateKey());
            signature.update(proof);
            JSONObject authentication = request("authenticate", null, Base64.getEncoder().encodeToString(signature.sign()));
            if (!authentication.getBoolean("accepted")) throw new IOException("The Mac rejected this device.");
            viewOnly = authentication.optBoolean("viewOnly", true);
            return credential;
        } catch (GeneralSecurityException error) {
            throw new IOException("The phone couldn’t access its Omux pairing key.", error);
        }
    }

    boolean isViewOnly() { return viewOnly; }

    private static synchronized KeyStore.PrivateKeyEntry deviceIdentity() throws GeneralSecurityException, IOException {
        KeyStore store = KeyStore.getInstance("AndroidKeyStore");
        store.load(null);
        if (!store.containsAlias(KEY_ALIAS)) {
            KeyPairGenerator generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore");
            generator.initialize(new KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_SIGN)
                    .setAlgorithmParameterSpec(new ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_SHA256)
                    .build());
            generator.generateKeyPair();
        }
        KeyStore.Entry entry = store.getEntry(KEY_ALIAS, null);
        if (entry instanceof KeyStore.PrivateKeyEntry key) return key;
        throw new GeneralSecurityException("Device key unavailable");
    }

    private void establish(Socket socket, Pairing pairing) throws IOException {
        if (embedded != null) embedded.connect(socket, pairing, TIMEOUT_MS);
        else socket.connect(new InetSocketAddress(pairing.host(), pairing.port()), TIMEOUT_MS);
        socket.setSoTimeout(TIMEOUT_MS);
        socket.setTcpNoDelay(true);

        TlsClientProtocol tls = new TlsClientProtocol(socket.getInputStream(), socket.getOutputStream());
        tls.connect(new PSKTlsClient(new BcTlsCrypto(new SecureRandom()),
                new BasicTlsPSKIdentity("omux-mobile-v2", pairing.key())) {
            @Override
            protected ProtocolVersion[] getSupportedVersions() {
                return ProtocolVersion.TLSv12.only();
            }

            @Override
            protected int[] getSupportedCipherSuites() {
                return new int[] {CipherSuite.TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256};
            }

            @Override
            public void notifyHandshakeComplete() throws IOException {
                super.notifyHandshakeComplete();
                proof = context.exportKeyingMaterial(PROOF_LABEL, EXPORTER_CONTEXT, 32);
                byte[] digits = context.exportKeyingMaterial(CONFIRMATION_LABEL, EXPORTER_CONTEXT, 4);
                long value = 0;
                for (byte digit : digits) value = (value << 8) | (digit & 255L);
                pairingCode = String.format(Locale.ROOT, "%06d", value % 1_000_000);
            }
        });

        input = new BufferedInputStream(tls.getInputStream());
        output = tls.getOutputStream();
    }

    List<Terminal> sessions() throws IOException, JSONException {
        JSONObject list = request("list", null, null);
        JSONArray items = list.getJSONArray("sessions");
        List<Terminal> terminals = new ArrayList<>(items.length());
        for (int index = 0; index < items.length(); index++) {
            JSONObject item = items.getJSONObject(index);
            String title = item.getString("title");
            terminals.add(new Terminal(item.getString("id"), title.isEmpty() ? "Terminal" : title,
                    item.getString("directory"), item.getBoolean("isRunning"),
                    item.optString("codexAction", ""), item.optBoolean("requiresMacReview"),
                    item.optString("attentionID", null), list.optString("trustedSession", null)));
        }
        return terminals;
    }

    String screen(String id) throws IOException, JSONException {
        JSONArray lines = request("screen", id, null).getJSONObject("screen").getJSONArray("lines");
        int end = lines.length();
        while (end > 0 && lines.getString(end - 1).isEmpty()) end--;
        StringBuilder screen = new StringBuilder();
        for (int index = 0; index < end; index++) {
            if (index != 0) screen.append('\n');
            screen.append(lines.getString(index));
        }
        return screen.toString();
    }

    void send(String id, String value, String attention, String grant) throws IOException, JSONException {
        byte[] bytes = value.getBytes(StandardCharsets.UTF_8);
        if (bytes.length == 0 || bytes.length > 65_536) {
            throw new Rejected("Terminal input must be between 1 and 65,536 bytes.");
        }
        request("input", id, Base64.getEncoder().encodeToString(bytes), attention, grant);
    }

    private JSONObject request(String operation, String sessionId, String bytes) throws IOException, JSONException {
        return request(operation, sessionId, bytes, null, null);
    }

    private JSONObject request(String operation, String sessionId, String bytes, String attention, String grant)
            throws IOException, JSONException {
        String id = UUID.randomUUID().toString();
        JSONObject request = new JSONObject().put("id", id).put("operation", operation)
                .put("sessionID", sessionId).put("bytes", bytes)
                .put("attentionID", attention).put("trustedSession", grant);
        output.write((request + "\n").getBytes(StandardCharsets.UTF_8));
        output.flush();

        ByteArrayOutputStream frame = new ByteArrayOutputStream();
        for (int value; (value = input.read()) != '\n'; ) {
            if (value == -1) throw new EOFException();
            if (frame.size() == FRAME_LIMIT) throw new IOException("Reply too large");
            frame.write(value);
        }

        JSONObject reply = new JSONObject(new String(frame.toByteArray(), StandardCharsets.UTF_8));
        if (!id.equalsIgnoreCase(reply.getString("id"))) throw new IOException("Unexpected reply");
        if (reply.has("error")) throw new Rejected(reply.getString("error"));
        return reply;
    }

    @Override
    public synchronized void close() {
        closed = true;
        try {
            socket.close();
        } catch (IOException ignored) {
            // Closing is best effort. The socket is never reused.
        }
    }

    static final class Rejected extends IOException {
        Rejected(String message) {
            super(message);
        }
    }
}
