/*
 * Copyright (C) 2026 piko <https://github.com/crimera/piko>
 *
 * See the included NOTICE file for GPLv3 §7(b) terms that apply to this code.
 */

package app.morphe.extension.twitter.core;

import android.content.Context;
import android.content.SharedPreferences;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

import app.morphe.extension.crimera.PikoUtils;
import app.morphe.extension.shared.Utils;
import app.morphe.extension.twitter.Pref;
import app.morphe.extension.twitter.patches.HiddenPostsLog;
import app.morphe.extension.twitter.patches.country.CountryLookup;
import app.morphe.extension.twitter.settings.Settings;
import app.morphe.extension.twitter.settings.SettingsStatus;

/**
 * The Rust decision core (libpiko_core.so), written by the patch into
 * {@code lib/<abi>/}. The hot path — every timeline entry — asks {@link #verdict}
 * first; the Java path stays as the fallback for an entry with no verdict (a
 * timeline replayed from a cache) and whenever the library failed to load, so
 * the app behaves exactly like the original build either way.
 */
public final class PikoCore {
    private static boolean loaded;
    private static boolean initTried;

    // 0 = keep, 1 = hide, 2 = no verdict (the Java path decides).
    public static final int KEEP = 0, HIDE = 1, UNKNOWN = 2;

    private PikoCore() {
    }

    /** Loads the library and opens the country database once, on first use. */
    private static void init() {
        if (initTried) return;
        initTried = true;
        try {
            System.loadLibrary("piko_core");
            loaded = true;
        } catch (Throwable t) {
            PikoUtils.logger(t);
        }
        if (loaded) {
            try {
                Context context = Utils.getContext();
                if (context != null) {
                    nInit(context.getDatabasePath("piko_countries.db").getAbsolutePath());
                }
            } catch (Throwable t) {
                PikoUtils.logger(t);
            }
            syncConfig();
            listenForSettings();
        }
    }

    // region Settings sync

    /**
     * Pushes the effective settings, using the exact expressions the static
     * blocks of the patched classes gate with (`Pref.X() && SettingsStatus.X`),
     * and re-reads them whenever a preference changes.
     */
    public static void syncConfig() {
        if (!loaded) return;
        boolean hideReplies;
        try {
            hideReplies = Boolean.TRUE.equals(app.morphe.extension.twitter.Utils.getBooleanPref(Settings.MUTE_HIDE_REPLIES_TO_HIDDEN));
        } catch (Throwable t) {
            hideReplies = Settings.MUTE_HIDE_REPLIES_TO_HIDDEN.defaultValue;
        }
        // Reading the blocked list also performs its legacy-default migration
        // and registers its listener; the raw string then reflects it.
        boolean blockEnabled = false;
        String blockedRaw = "";
        try {
            java.util.List<String> blocked = app.morphe.extension.twitter.patches.country.CountryFilter.blockedListForCore();
            blockEnabled = !blocked.isEmpty();
            blockedRaw = app.morphe.extension.twitter.Utils.getStringPref(Settings.COUNTRY_BLOCKED);
            if (!blockEnabled) blockedRaw = "";
        } catch (Throwable ignored) {
        }

        StringBuilder json = new StringBuilder(320);
        json.append("{\"hideAds\":").append(Pref.hideAds() && SettingsStatus.hideAds)
                .append(",\"hideWTF\":").append(Pref.hideWTF() && SettingsStatus.hideWTF)
                .append(",\"hideCTS\":").append(Pref.hideCTS() && SettingsStatus.hideCTS)
                .append(",\"hideCTJ\":").append(Pref.hideCTJ() && SettingsStatus.hideCTJ)
                .append(",\"hideDetailedPosts\":").append(Pref.hideDetailedPosts() && SettingsStatus.hideDetailedPosts)
                .append(",\"hideRBMK\":").append(Pref.hideRBMK() && SettingsStatus.hideRBMK)
                .append(",\"hidePinnedPosts\":").append(Pref.hideRPinnedPosts() && SettingsStatus.hideRPinnedPosts)
                .append(",\"hidePremiumPrompt\":").append(Pref.hidePremiumPrompt() && SettingsStatus.hidePremiumPrompt)
                .append(",\"hideTopPeopleSearch\":").append(Pref.hideTopPeopleSearch() && SettingsStatus.hideTopPeopleSearch)
                .append(",\"hideTodaysNews\":").append(Pref.hideTodaysNews() && SettingsStatus.hideTodaysNews)
                .append(",\"hideExploreTrends\":").append(Pref.hideExploreTrends() && SettingsStatus.hideExploreItems)
                .append(",\"hideExplorePostsForYou\":").append(Pref.hideExplorePostsForYou() && SettingsStatus.hideExploreItems)
                .append(",\"hidePaidPartnership\":").append(Pref.hidePaidPartnership() && SettingsStatus.hideSponsoredPosts)
                .append(",\"hideAdLabel\":").append(Pref.hideAdLabel() && SettingsStatus.hideSponsoredPosts);
        json.append(",\"allowAds\":").append(jsonString(Pref.getAdsAllowedAccounts()));
        json.append(",\"countryBlockEnabled\":").append(blockEnabled);
        json.append(",\"blockedCountries\":").append(jsonString(blockedRaw));
        boolean showFlags;
        try {
            showFlags = Boolean.TRUE.equals(app.morphe.extension.twitter.Utils.getBooleanPref(Settings.COUNTRY_SHOW_FLAGS));
        } catch (Throwable t) {
            showFlags = Settings.COUNTRY_SHOW_FLAGS.defaultValue;
        }
        json.append(",\"showFlags\":").append(showFlags);
        json.append(",\"hideRepliesToHidden\":").append(hideReplies);
        String mutedQuotes;
        try {
            mutedQuotes = app.morphe.extension.twitter.Utils.getStringPref(Settings.MUTE_MUTED_QUOTES);
        } catch (Throwable t) {
            mutedQuotes = Settings.MUTE_MUTED_QUOTES.defaultValue;
        }
        json.append(",\"mutedQuotes\":").append(jsonString(mutedQuotes));
        json.append('}');
        nUpdateConfig(json.toString());
    }

    private static String jsonString(String s) {
        if (s == null) s = "";
        StringBuilder out = new StringBuilder(s.length() + 8);
        out.append('"');
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            switch (c) {
                case '"': out.append("\\\""); break;
                case '\\': out.append("\\\\"); break;
                case '\n': out.append("\\n"); break;
                case '\r': out.append("\\r"); break;
                case '\t': out.append("\\t"); break;
                default:
                    if (c < 0x20) out.append(String.format("\\u%04x", (int) c));
                    else out.append(c);
            }
        }
        out.append('"');
        return out.toString();
    }

    /** Re-syncs whenever a preference changes. */
    private static void listenForSettings() {
        try {
            Context context = Utils.getContext();
            if (context == null) return;
            SharedPreferences prefs = context.getSharedPreferences(Settings.SHARED_PREF_NAME, Context.MODE_PRIVATE);
            prefs.registerOnSharedPreferenceChangeListener((p, key) -> syncConfig());
        } catch (Throwable ignored) {
        }
    }

    /** Whether the Rust core loaded (and initializes it on first call). */
    public static boolean loaded() {
        init();
        return loaded;
    }

    // endregion

    // region The response pre-pass (the Jackson InputStream hook)

    /**
     * The response hook: one Rust pass over the raw body publishes the
     * verdicts before X parses the response. Returns a replay of the same
     * bytes (the ResponseLogger pattern), so X's own parsing is untouched.
     */
    public static InputStream preParse(InputStream inputStream) {
        init();
        byte[] body = readAll(inputStream);
        if (loaded && body != null) {
            try {
                byte[] effects = nPreParse(body);
                if (effects != null) applyEffects(effects);
            } catch (Throwable t) {
                PikoUtils.logger(t);
            }
        }
        return body == null ? inputStream : new ByteArrayInputStream(body);
    }

    private static byte[] readAll(InputStream in) {
        try {
            ByteArrayOutputStream out = new ByteArrayOutputStream(Math.max(8192, in.available()));
            byte[] buf = new byte[16384];
            for (int n; (n = in.read(buf)) > 0; ) out.write(buf, 0, n);
            in.close();
            return out.toByteArray();
        } catch (Throwable t) {
            PikoUtils.logger(t);
            return null;
        }
    }

    /** The side effects the Rust pass asks for: hidden-log entries and lookups. */
    private static void applyEffects(byte[] effects) {
        try {
            org.json.JSONObject json = new org.json.JSONObject(new String(effects, StandardCharsets.UTF_8));
            org.json.JSONArray logs = json.optJSONArray("logs");
            if (logs != null) {
                for (int i = 0; i < logs.length(); i++) {
                    org.json.JSONArray entry = logs.optJSONArray(i);
                    if (entry == null || entry.length() < 3) continue;
                    HiddenPostsLog.record(
                            entry.optString(0),
                            entry.isNull(1) ? null : entry.optString(1),
                            entry.isNull(2) ? null : entry.optString(2));
                }
            }
            org.json.JSONArray lookups = json.optJSONArray("lookups");
            if (lookups != null) {
                for (int i = 0; i < lookups.length(); i++) {
                    String handle = lookups.optString(i);
                    if (handle != null && !handle.isEmpty()) CountryLookup.request(handle);
                }
            }
        } catch (Throwable t) {
            PikoUtils.logger(t);
        }
    }

    // endregion

    // region The verdict (the hot path)

    /** KEEP, HIDE, or UNKNOWN when the core has no verdict for the entry. */
    public static int verdict(String entryId) {
        if (entryId == null || !loaded) return UNKNOWN;
        return nVerdict(entryId);
    }

    // endregion

    // region Facade calls the patched classes keep their shapes with

    /** `CountryFilter.hideReason` on the Rust store; null = not blocked. */
    public static String countryHideReason(String handle) {
        if (!loaded || handle == null) return null;
        String reason = nCountryHideReason(handle);
        return reason != null && reason.isEmpty() ? null : reason;
    }

    /** Whether a lookup should be requested for an unknown author. */
    public static boolean countryUnknown(String handle) {
        if (!loaded || handle == null) return false;
        String reason = nCountryHideReason(handle);
        return reason != null && reason.isEmpty();
    }

    /** The known country of a handle, or null. */
    public static String countryOf(String handle) {
        if (!loaded || handle == null) {
            return app.morphe.extension.twitter.patches.country.CountryStore.country(handle);
        }
        return nCountryOf(handle);
    }

    /** The flag emoji for a country, or null (the Java table when the core is missing). */
    public static String flagFor(String country) {
        if (!loaded || country == null) {
            return app.morphe.extension.twitter.patches.country.Countries.flagFor(country);
        }
        return nFlagFor(country);
    }

    /** The region kind for a country name, or null. */
    public static String regionKind(String country) {
        if (!loaded || country == null) {
            return app.morphe.extension.twitter.patches.country.Countries.regionKind(country);
        }
        return nRegionKind(country);
    }

    /** A full `CountryStore` record from the core, or null. */
    public static app.morphe.extension.twitter.patches.country.CountryStore.Record storeGet(String handle) {
        if (!loaded || handle == null) return null;
        String json = nStoreGet(handle);
        if (json == null) return null;
        try {
            org.json.JSONObject o = new org.json.JSONObject(json);
            app.morphe.extension.twitter.patches.country.CountryStore.Record rec =
                    new app.morphe.extension.twitter.patches.country.CountryStore.Record();
            rec.country = o.isNull("co") ? null : o.optString("co");
            rec.source = o.isNull("src") ? null : o.optString("src");
            rec.accurate = o.optBoolean("acc", true);
            rec.cloudAskedAt = o.optLong("cq");
            rec.xAskedAt = o.optLong("xq");
            rec.xAnsweredAt = o.optLong("xa");
            rec.contributedAt = o.optLong("ct");
            rec.contributedCountry = o.isNull("cco") ? null : o.optString("cco");
            return rec;
        } catch (Throwable t) {
            PikoUtils.logger(t);
            return null;
        }
    }

    public static boolean storePutFromX(String handle, String country, boolean accurate) {
        return loaded && nStorePutFromX(handle, country, accurate);
    }

    public static boolean storePutFromCloud(String handle, String country, boolean accurate) {
        return loaded && nStorePutFromCloud(handle, country, accurate);
    }

    public static void storeMarkXAsked(String handle) {
        if (loaded) nStoreMarkXAsked(handle);
    }

    public static void storeMarkContributed(String handle, String country) {
        if (loaded) nStoreMarkContributed(handle, country);
    }

    public static boolean storeNeedsCloud(String handle, long now) {
        return loaded && nStoreNeedsCloud(handle, now);
    }

    public static boolean storeNeedsX(String handle, long now) {
        return loaded && nStoreNeedsX(handle, now);
    }

    public static int storeCount() {
        return loaded ? nStoreCount() : 0;
    }

    public static void storeClear() {
        if (loaded) nStoreClear();
    }

    // endregion

    // region Shared state with the Java fallback path

    public static boolean isHidden(long id) {
        return loaded && nIsHidden(id);
    }

    public static long quotedOf(long id) {
        return loaded ? nQuotedOf(id) : 0L;
    }

    public static void rememberHidden(long id) {
        if (loaded) nRememberHidden(id);
    }

    public static void rememberQuote(long id, long quotedId) {
        if (loaded) nRememberQuote(id, quotedId);
    }

    public static boolean isQuoteMuted(long quotedId) {
        return loaded && nIsQuoteMuted(quotedId);
    }

    // endregion

    // region Native methods

    private static native void nInit(String dbPath);

    private static native void nUpdateConfig(String json);

    private static native byte[] nPreParse(byte[] body);

    private static native int nVerdict(String entryId);

    private static native String nCountryHideReason(String handle);

    private static native String nCountryOf(String handle);

    private static native String nFlagFor(String country);

    private static native String nRegionKind(String country);

    private static native boolean nStorePutFromX(String handle, String country, boolean accurate);

    private static native boolean nStorePutFromCloud(String handle, String country, boolean accurate);

    private static native void nStoreMarkXAsked(String handle);

    private static native void nStoreMarkContributed(String handle, String country);

    private static native boolean nStoreNeedsCloud(String handle, long now);

    private static native boolean nStoreNeedsX(String handle, long now);

    private static native int nStoreCount();

    private static native String nStoreGet(String handle);

    private static native void nStoreClear();

    private static native boolean nIsHidden(long id);

    private static native long nQuotedOf(long id);

    private static native void nRememberHidden(long id);

    private static native void nRememberQuote(long id, long quotedId);

    private static native boolean nIsQuoteMuted(long quotedId);

    // endregion
}
