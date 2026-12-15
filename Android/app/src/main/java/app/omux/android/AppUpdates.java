package app.omux.android;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.os.Build;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.Set;

import javax.net.ssl.HttpsURLConnection;

final class AppUpdates {
    private static final String REPOSITORY = "Omnix-hq/omux";
    private static final String ASSET = "omux-android.apk";
    private static final long MAX_APK_BYTES = 100L * 1024 * 1024;
    private static final Set<String> DOWNLOAD_HOSTS = new HashSet<>(Arrays.asList(
            "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"));

    record Update(String version, URI uri, String digest, long size) {}

    static Update latest(String installedVersion) throws IOException, JSONException {
        URI endpoint = URI.create("https://api.github.com/repos/" + REPOSITORY + "/releases/latest");
        HttpsURLConnection connection = connect(endpoint, Collections.singleton("api.github.com"));
        try (InputStream input = connection.getInputStream()) {
            ByteArrayOutputStream body = new ByteArrayOutputStream();
            transfer(input, body, 1024 * 1024, null);
            JSONObject release = new JSONObject(body.toString(StandardCharsets.UTF_8.name()));
            if (release.getBoolean("draft") || release.getBoolean("prerelease")) return null;
            String tag = release.getString("tag_name");
            if (!tag.matches("v[0-9]{1,9}\\.[0-9]{1,9}\\.[0-9]{1,9}")
                    || !isNewer(tag.substring(1), installedVersion)) return null;
            JSONArray assets = release.getJSONArray("assets");
            for (int i = 0; i < assets.length(); i++) {
                JSONObject asset = assets.getJSONObject(i);
                if (!ASSET.equals(asset.getString("name"))) continue;
                String expected = "https://github.com/" + REPOSITORY + "/releases/download/" + tag + "/" + ASSET;
                String digest = asset.optString("digest");
                long size = asset.optLong("size");
                if (!expected.equals(asset.getString("browser_download_url"))
                        || !digest.matches("sha256:[0-9a-f]{64}") || size <= 0 || size > MAX_APK_BYTES) {
                    throw new IOException("Invalid update metadata.");
                }
                return new Update(tag.substring(1), URI.create(expected), digest.substring(7), size);
            }
            return null;
        } finally {
            connection.disconnect();
        }
    }

    static File download(Context context, Update update) throws IOException, PackageManager.NameNotFoundException {
        File directory = new File(context.getCacheDir(), "updates");
        if (!directory.isDirectory() && !directory.mkdir()) throw new IOException("Couldn’t prepare the update.");
        File file = File.createTempFile("omux-", ".apk", directory);
        boolean keep = false;
        HttpsURLConnection connection = null;
        try {
            MessageDigest hash = sha256();
            connection = connect(update.uri(), DOWNLOAD_HOSTS);
            long count;
            try (InputStream input = connection.getInputStream(); FileOutputStream output = new FileOutputStream(file)) {
                count = transfer(input, output, update.size(), hash);
            }
            if (count != update.size() || !update.digest().equals(hex(hash.digest()))) {
                throw new IOException("The update checksum didn’t match.");
            }
            verifyPackage(context, file, update.version());
            keep = true;
            return file;
        } finally {
            if (connection != null) connection.disconnect();
            if (!keep) file.delete();
        }
    }

    @SuppressWarnings("deprecation")
    private static void verifyPackage(Context context, File file, String version)
            throws IOException, PackageManager.NameNotFoundException {
        PackageManager manager = context.getPackageManager();
        boolean modern = Build.VERSION.SDK_INT >= 28;
        int flags = modern ? PackageManager.GET_SIGNING_CERTIFICATES : PackageManager.GET_SIGNATURES;
        PackageInfo installed = manager.getPackageInfo(context.getPackageName(), flags);
        PackageInfo candidate = manager.getPackageArchiveInfo(file.getAbsolutePath(), flags);
        if (candidate == null || !context.getPackageName().equals(candidate.packageName)
                || !version.equals(candidate.versionName)
                || (modern ? candidate.getLongVersionCode() <= installed.getLongVersionCode()
                           : candidate.versionCode <= installed.versionCode)) {
            throw new IOException("The update is not a newer Omux package for this app.");
        }
        Signature[] current = modern && installed.signingInfo != null ? installed.signingInfo.getApkContentsSigners() : installed.signatures;
        Signature[] replacement = modern && candidate.signingInfo != null ? candidate.signingInfo.getApkContentsSigners() : candidate.signatures;
        if (current == null || current.length == 0 || replacement == null
                || !Arrays.asList(current).containsAll(Arrays.asList(replacement))
                || !Arrays.asList(replacement).containsAll(Arrays.asList(current))) {
            throw new IOException("The update uses a different signing key from the installed app.");
        }
    }

    private static HttpsURLConnection connect(URI uri, Set<String> hosts) throws IOException {
        for (int redirects = 0; redirects <= 4; redirects++) {
            if (!"https".equals(uri.getScheme()) || !hosts.contains(uri.getHost())
                    || uri.getUserInfo() != null || (uri.getPort() != -1 && uri.getPort() != 443)) {
                throw new IOException("The update server address isn’t allowed.");
            }
            HttpsURLConnection connection = (HttpsURLConnection) uri.toURL().openConnection();
            connection.setInstanceFollowRedirects(false);
            connection.setConnectTimeout(10_000);
            connection.setReadTimeout(15_000);
            connection.setRequestProperty("Accept-Encoding", "identity");
            try {
                int status = connection.getResponseCode();
                if (status == 200) return connection;
                String location = connection.getHeaderField("Location");
                if (status < 300 || status > 399 || location == null) {
                    throw new IOException("GitHub couldn’t provide an update.");
                }
                uri = uri.resolve(location);
            } catch (IllegalArgumentException | IOException error) {
                connection.disconnect();
                throw new IOException("Couldn’t reach the update server.", error);
            }
            connection.disconnect();
        }
        throw new IOException("The update server redirected too many times.");
    }

    private static long transfer(InputStream input, java.io.OutputStream output, long limit, MessageDigest hash)
            throws IOException {
        long count = 0;
        byte[] buffer = new byte[32 * 1024];
        for (int read; (read = input.read(buffer)) != -1;) {
            count += read;
            if (count > limit) throw new IOException("The update exceeded its expected size.");
            output.write(buffer, 0, read);
            if (hash != null) hash.update(buffer, 0, read);
        }
        return count;
    }

    static boolean isNewer(String candidate, String installed) {
        if (!candidate.matches("[0-9]{1,9}\\.[0-9]{1,9}\\.[0-9]{1,9}")
                || !installed.matches("[0-9]{1,9}\\.[0-9]{1,9}\\.[0-9]{1,9}")) return false;
        String[] next = candidate.split("\\.");
        String[] current = installed.split("\\.");
        for (int i = 0; i < 3; i++) {
            int result = Integer.compare(Integer.parseInt(next[i]), Integer.parseInt(current[i]));
            if (result != 0) return result > 0;
        }
        return false;
    }

    private static MessageDigest sha256() {
        try { return MessageDigest.getInstance("SHA-256"); }
        catch (NoSuchAlgorithmException error) { throw new AssertionError(error); }
    }

    private static String hex(byte[] bytes) {
        StringBuilder hex = new StringBuilder(bytes.length * 2);
        for (byte value : bytes) {
            hex.append(Character.forDigit((value >>> 4) & 15, 16));
            hex.append(Character.forDigit(value & 15, 16));
        }
        return hex.toString();
    }
}
