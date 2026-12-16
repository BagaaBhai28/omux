package app.omux.android;

import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;

import java.io.ByteArrayInputStream;
import java.io.File;
import java.io.IOException;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.Set;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.fail;

public class AppUpdateVerificationTest {
    private static final String PACKAGE = "app.omux.android";
    private static final String VERSION = "2.0.0";
    private static final String ASSET_URI =
            "https://github.com/Omnix-hq/omux/releases/download/v2.0.0/omux-android.apk";
    private static final byte[] APK = "synthetic update bytes".getBytes(StandardCharsets.UTF_8);
    private static final Set<String> SIGNERS = Set.of("fixture certificate");
    private static final AppUpdates.PackageIdentity INSTALLED =
            new AppUpdates.PackageIdentity(PACKAGE, "1.0.0", 10, SIGNERS);
    private static final AppUpdates.PackageIdentity CANDIDATE =
            new AppUpdates.PackageIdentity(PACKAGE, VERSION, 11, SIGNERS);

    @Rule public final TemporaryFolder cache = new TemporaryFolder();

    @Test
    public void handsOffOnlyTheVerifiedFile() throws Exception {
        AppUpdates.Update release = readRelease(ASSET_URI, "sha256:" + digest(), APK.length);

        assertEquals(new AppUpdates.Update(VERSION, URI.create(ASSET_URI), digest(), APK.length), release);
        File file = AppUpdates.download(cache.getRoot(), release, () -> new ByteArrayInputStream(APK), downloaded -> {
            assertArrayEquals(APK, Files.readAllBytes(downloaded.toPath()));
            AppUpdates.verifyPackage(INSTALLED, CANDIDATE, PACKAGE, release.version());
        });

        assertArrayEquals(APK, Files.readAllBytes(file.toPath()));
        assertArrayEquals(new String[]{file.getName()}, new File(cache.getRoot(), "updates").list());
    }

    @Test
    public void rejectsInvalidReleaseMetadata() throws Exception {
        String digest = "sha256:" + digest();
        assertEquals("Invalid update metadata.", assertThrows(IOException.class,
                () -> readRelease("https://example.invalid/omux-android.apk", digest, APK.length)).getMessage());
        assertEquals("Invalid update metadata.", assertThrows(IOException.class,
                () -> readRelease(ASSET_URI, "sha256:invalid", APK.length)).getMessage());
        assertEquals("Invalid update metadata.", assertThrows(IOException.class,
                () -> readRelease(ASSET_URI, digest, 0)).getMessage());
        assertEquals("Invalid update metadata.", assertThrows(IOException.class,
                () -> readRelease(ASSET_URI, digest, 100L * 1024 * 1024 + 1)).getMessage());
        assertArrayEquals(new String[0], cache.getRoot().list());
    }

    @Test
    public void rejectsWrongDigestBeforePackageVerificationAndRemovesTheTemporaryFile() throws Exception {
        AppUpdates.Update release = readRelease(ASSET_URI, "sha256:" + digest(), APK.length);
        byte[] changed = APK.clone();
        changed[0] ^= 1;
        IOException error = assertThrows(IOException.class, () -> AppUpdates.download(cache.getRoot(), release,
                () -> new ByteArrayInputStream(changed), file -> fail("Unexpected package verification")));

        assertEquals("The update checksum didn’t match.", error.getMessage());
        assertNoDownloads();
    }

    @Test
    public void rejectsWrongLengthAndRemovesTheTemporaryFile() throws Exception {
        AppUpdates.Update release = readRelease(ASSET_URI, "sha256:" + digest(), APK.length);
        AppUpdates.PackageCheck unexpected = file -> fail("Unexpected package verification");
        IOException truncated = assertThrows(IOException.class, () -> AppUpdates.download(cache.getRoot(), release,
                () -> new ByteArrayInputStream(Arrays.copyOf(APK, APK.length - 1)), unexpected));
        assertEquals("The update checksum didn’t match.", truncated.getMessage());
        assertNoDownloads();

        IOException oversized = assertThrows(IOException.class, () -> AppUpdates.download(cache.getRoot(), release,
                () -> new ByteArrayInputStream(Arrays.copyOf(APK, APK.length + 1)), unexpected));
        assertEquals("The update exceeded its expected size.", oversized.getMessage());
        assertNoDownloads();
    }

    @Test
    public void removesTheTemporaryFileWhenTheDownloadCannotOpen() throws Exception {
        AppUpdates.Update release = readRelease(ASSET_URI, "sha256:" + digest(), APK.length);
        IOException error = assertThrows(IOException.class, () -> AppUpdates.download(cache.getRoot(), release,
                () -> { throw new IOException("Fixture download could not open."); },
                file -> fail("Unexpected package verification")));

        assertEquals("Fixture download could not open.", error.getMessage());
        assertNoDownloads();
    }

    @Test
    public void rejectsWrongPackageIdentityAndRemovesTheTemporaryFile() throws Exception {
        AppUpdates.PackageIdentity wrongApp = new AppUpdates.PackageIdentity("app.omux.fixture", VERSION, 11, SIGNERS);
        AppUpdates.PackageIdentity wrongVersion = new AppUpdates.PackageIdentity(PACKAGE, "3.0.0", 11, SIGNERS);
        AppUpdates.PackageIdentity nonNewer = new AppUpdates.PackageIdentity(PACKAGE, VERSION, 10, SIGNERS);
        String message = "The update is not a newer Omux package for this app.";

        assertRejectedPackage(wrongApp, message);
        assertRejectedPackage(wrongVersion, message);
        assertRejectedPackage(nonNewer, message);
        assertRejectedPackage(null, message);
    }

    @Test
    public void rejectsDifferentOrMissingSignersAndRemovesTheTemporaryFile() throws Exception {
        String message = "The update uses a different signing key from the installed app.";
        assertRejectedPackage(new AppUpdates.PackageIdentity(PACKAGE, VERSION, 11, Set.of("other certificate")), message);
        assertRejectedPackage(new AppUpdates.PackageIdentity(PACKAGE, VERSION, 11, Set.of()), message);
        assertRejectedPackage(new AppUpdates.PackageIdentity(
                PACKAGE, VERSION, 11, Set.of("fixture certificate", "other certificate")), message);
    }

    private void assertRejectedPackage(AppUpdates.PackageIdentity candidate, String message) throws Exception {
        AppUpdates.Update release = readRelease(ASSET_URI, "sha256:" + digest(), APK.length);
        IOException error = assertThrows(IOException.class, () -> AppUpdates.download(cache.getRoot(), release,
                () -> new ByteArrayInputStream(APK), file ->
                        AppUpdates.verifyPackage(INSTALLED, candidate, PACKAGE, release.version())));
        assertEquals(message, error.getMessage());
        assertNoDownloads();
    }

    private void assertNoDownloads() {
        assertArrayEquals(new String[0], new File(cache.getRoot(), "updates").list());
    }

    private static AppUpdates.Update readRelease(String uri, String digest, long size) throws Exception {
        JSONObject asset = new JSONObject()
                .put("name", "omux-android.apk")
                .put("browser_download_url", uri)
                .put("digest", digest)
                .put("size", size);
        JSONObject release = new JSONObject()
                .put("draft", false)
                .put("prerelease", false)
                .put("tag_name", "v" + VERSION)
                .put("assets", new JSONArray().put(asset));
        return AppUpdates.readRelease(
                new ByteArrayInputStream(release.toString().getBytes(StandardCharsets.UTF_8)), "1.0.0");
    }

    private static String digest() throws Exception {
        return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(APK));
    }
}
