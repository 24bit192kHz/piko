/*
 * Copyright (C) 2026 piko <https://github.com/crimera/piko>
 *
 * See the included NOTICE file for GPLv3 §7(b) terms that apply to this code.
 */

package app.morphe.extension.twitter.patches.voice;

import java.util.ArrayList;
import java.util.List;

/**
 * One clean-up for every voice recording (X Chat notes sent and heard, voice posts): the pauses planned by Silero VAD
 * on the recording as it is (raised for the detector when quiet), background noise removed by DeepFilterNet3, the
 * kept parts joined with crossfades, and a quiet result raised towards -18 LUFS (BS.1770-4, boost only, peak -1 dBFS).
 * <p>Works on 16-bit samples and in pieces, so a 10 minute recording at 48 kHz needs about 130 MB at most.
 */
public final class VoiceEngine {
    /** Shortest result kept (X drops voice notes under a second), and the least a cut must save. */
    public static final double MIN_AFTER_S = 1.0, MIN_SAVED_S = 0.3, MIN_AFTER_RATIO = 0.15;
    /** Noise removal in pieces of this length with this much context on each side (DeepFilterNet3 is causal). */
    private static final int DENOISE_PIECE_S = 60, DENOISE_CONTEXT_S = 2;
    private static final int RESAMPLE_PIECE_S = 30;

    private VoiceEngine() {
    }

    public interface Denoiser {
        /** {@code pcm} without its background noise (same rate and length), or null if it can't (in {@code budgetMs}). */
        float[] denoise(float[] pcm, int rate, int budgetMs);
    }

    public static final class Options {
        public boolean cut = true, denoise = true, level = true;
        /** Time allowed for the noise removal (0 = no limit); past it the note is only cut. */
        public long budgetMs;
    }

    public static final class Result {
        public short[] pcm;
        public int rate;
        public double before, after;
        /** Kept source ranges {start, end}, seconds. */
        public List<double[]> kept = new ArrayList<>();
        /** Each kept part as {source start, source end, start in the result}, seconds. */
        public List<double[]> segments = new ArrayList<>();
        public boolean cut, denoised;
        public double gainDb;
        public long detectMs, denoiseMs, totalMs;

        public String describe() {
            return String.format(java.util.Locale.US, "%.2f -> %.2f s%s%s, gain %+.1f dB; detect %d ms, denoise %d ms, total %d ms",
                    before, after, cut ? ", pauses cut" : "", denoised ? ", noise removed" : "", gainDb, detectMs, denoiseMs, totalMs);
        }
    }

    public static Result process(short[] in, int rate, Options o, SileroVad vad, Denoiser denoiser) {
        long t0 = System.nanoTime();
        Result r = new Result();
        r.rate = rate;
        r.before = in.length / (double) rate;
        List<double[]> whole = new ArrayList<>();
        whole.add(new double[]{0, r.before});

        // 1. Pauses, planned on the recording as it is (as clearcut does), raised for the detector when quiet.
        List<double[]> keep = whole;
        if (o.cut && vad != null && r.before > MIN_AFTER_S) {
            float gain = (float) VoiceLevel.detectionGain(in, rate);
            float[] pcm16k = to16k(in, rate, gain);
            float[] probs = vad.probabilities(pcm16k);
            List<double[]> planned = VoiceCut.keep(VoiceCut.plan(probs, r.before), r.before);
            double after = splicedLength(in.length, rate, planned) / (double) rate;
            // Fail safes: a cut that would leave almost nothing is music or noise, not speech; a tiny one isn't worth it.
            if (after >= MIN_AFTER_S && after >= r.before * MIN_AFTER_RATIO && r.before - after >= MIN_SAVED_S) {
                keep = planned;
                r.cut = true;
            }
        }
        long t1 = System.nanoTime();
        r.detectMs = (t1 - t0) / 1_000_000;

        // 2. Background noise, removed from the parts kept (and the context around them).
        short[] source = in;
        if (o.denoise && denoiser != null) {
            short[] clean = denoise(in, rate, keep, denoiser, o.budgetMs);
            if (clean != null) {
                source = clean;
                r.denoised = true;
            }
        }
        long t2 = System.nanoTime();
        r.denoiseMs = (t2 - t1) / 1_000_000;

        // 3. The kept parts joined, then a quiet result raised.
        r.kept = keep;
        r.pcm = r.cut ? splice(source, rate, keep, r.segments) : source;
        if (!r.cut) r.segments.add(new double[]{0, r.before, 0});
        if (o.level) {
            double g = VoiceLevel.gain(r.pcm, rate);
            if (g != 1) {
                if (r.pcm == in) r.pcm = in.clone();
                VoiceLevel.apply(r.pcm, (float) g);
                r.gainDb = 20 * Math.log10(g);
            }
        }
        r.after = r.pcm.length / (double) rate;
        r.totalMs = (System.nanoTime() - t0) / 1_000_000;
        return r;
    }

    /** The whole note at 16 kHz for the detector, in pieces (each with context), scaled by {@code gain}, clamped. */
    static float[] to16k(short[] in, int rate, float gain) {
        float scale = gain / 32768f;
        if (rate == 16000) {
            float[] out = new float[in.length];
            for (int i = 0; i < in.length; i++) out[i] = Math.max(-1f, Math.min(1f, in[i] * scale));
            return out;
        }
        int g = gcd(rate, 16000), o = rate / g, n = 16000 / g;
        int piece = Math.max(o, (RESAMPLE_PIECE_S * rate) / o * o), pad = Math.max(o, rate / o * o); // ~1 s, whole steps
        int outLen = (int) Math.ceil(n * (long) in.length / (double) o);
        float[] out = new float[outLen];
        for (int a = 0; a < in.length; a += piece) {
            int b = Math.min(in.length, a + piece), pa = Math.max(0, a - pad), pb = Math.min(in.length, b + pad);
            float[] chunk = new float[pb - pa];
            for (int i = pa; i < pb; i++) chunk[i - pa] = Math.max(-1f, Math.min(1f, in[i] * scale));
            float[] res = VoiceCut.resample(chunk, rate, 16000);
            // a and pa are whole steps of o input samples, so the output positions are exact
            int from = (int) ((long) (a - pa) * n / o), dst = (int) ((long) a * n / o);
            int count = b == in.length ? outLen - dst : (int) ((long) (b - a) * n / o);
            count = Math.max(0, Math.min(count, Math.min(res.length - from, outLen - dst)));
            System.arraycopy(res, from, out, dst, count);
        }
        return out;
    }

    /**
     * {@code in} without its background noise, piece by piece with context on each side; only the pieces that hold
     * kept audio are processed (the rest is never heard). Null if the denoiser can't, or runs out of time.
     */
    static short[] denoise(short[] in, int rate, List<double[]> keep, Denoiser denoiser, long budgetMs) {
        long start = System.nanoTime();
        int piece = DENOISE_PIECE_S * rate, ctx = DENOISE_CONTEXT_S * rate;
        short[] out = new short[in.length];
        for (int a = 0; a < in.length; a += piece) {
            int b = Math.min(in.length, a + piece);
            if (!overlaps(keep, a / (double) rate, b / (double) rate)) continue;
            int pa = Math.max(0, a - ctx), pb = Math.min(in.length, b + ctx);
            float[] chunk = new float[pb - pa];
            for (int i = pa; i < pb; i++) chunk[i - pa] = in[i] / 32768f;
            int left = 0;
            if (budgetMs > 0) {
                long spent = (System.nanoTime() - start) / 1_000_000;
                left = (int) (budgetMs - spent);
                if (left < 100) return null;
            }
            float[] clean = denoiser.denoise(chunk, rate, left);
            if (clean == null || clean.length != chunk.length) return null;
            for (int i = a; i < b; i++) out[i] = toShort(clean[i - pa]);
        }
        return out;
    }

    private static boolean overlaps(List<double[]> keep, double a, double b) {
        for (double[] k : keep) if (k[0] < b && k[1] > a) return true;
        return false;
    }

    static short toShort(float v) {
        float s = v * 32768f;
        return (short) (s >= 32767f ? 32767 : s <= -32768f ? -32768 : Math.round(s));
    }

    // region splice (VoiceCut.splice on 16-bit samples)

    private static List<int[]> parts(int len, int sr, List<double[]> keep) {
        int fade = Math.max(1, sr * VoiceCut.CROSSFADE_MS / 1000);
        List<int[]> parts = new ArrayList<>();
        for (double[] k : keep) {
            int a = Math.max(0, (int) Math.round(k[0] * sr)), b = Math.min(len, (int) Math.round(k[1] * sr));
            if (b - a >= 2 * fade) parts.add(new int[]{a, b});
        }
        return parts;
    }

    static int splicedLength(int len, int sr, List<double[]> keep) {
        int fade = Math.max(1, sr * VoiceCut.CROSSFADE_MS / 1000);
        List<int[]> p = parts(len, sr, keep);
        if (p.isEmpty()) return 0;
        int total = 0;
        for (int[] x : p) total += x[1] - x[0];
        return total - (p.size() - 1) * fade;
    }

    /** The kept parts back to back, each join a short linear crossfade (no clicks). */
    static short[] splice(short[] pcm, int sr, List<double[]> keep, List<double[]> segments) {
        int fade = Math.max(1, sr * VoiceCut.CROSSFADE_MS / 1000);
        List<int[]> p = parts(pcm.length, sr, keep);
        short[] out = new short[splicedLength(pcm.length, sr, keep)];
        int o = 0;
        for (int k = 0; k < p.size(); k++) {
            int a = p.get(k)[0], b = p.get(k)[1];
            if (k == 0) {
                System.arraycopy(pcm, a, out, 0, b - a);
                o = b - a;
                segments.add(new double[]{a / (double) sr, b / (double) sr, 0});
                continue;
            }
            segments.add(new double[]{a / (double) sr, b / (double) sr, (o - fade) / (double) sr});
            int start = o - fade;
            for (int i = 0; i < fade; i++) {
                float w = (i + 0.5f) / fade;
                out[start + i] = (short) Math.round(out[start + i] * (1f - w) + pcm[a + i] * w);
            }
            System.arraycopy(pcm, a + fade, out, o, b - a - fade);
            o += b - a - fade;
        }
        return out;
    }

    // endregion

    public static short[] toShorts(float[] x) {
        short[] s = new short[x.length];
        for (int i = 0; i < x.length; i++) s[i] = toShort(x[i]);
        return s;
    }

    private static int gcd(int a, int b) {
        while (b != 0) {
            int t = a % b;
            a = b;
            b = t;
        }
        return a;
    }
}
