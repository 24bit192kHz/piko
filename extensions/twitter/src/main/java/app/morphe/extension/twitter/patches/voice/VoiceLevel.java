/*
 * Copyright (C) 2026 piko <https://github.com/crimera/piko>
 *
 * See the included NOTICE file for GPLv3 §7(b) terms that apply to this code.
 */

package app.morphe.extension.twitter.patches.voice;

/**
 * Loudness leveling: ITU-R BS.1770-4 integrated loudness (K-weighting, 400 ms blocks with 75% overlap, the absolute
 * -70 LUFS and relative -10 LU gates), then one gain for the whole note towards {@link #TARGET_LUFS}. Only quiet notes
 * are raised (the microphone has no automatic gain), never above {@link #PEAK}, and loud ones are left as they are.
 * Pure Java, no Android classes.
 */
public final class VoiceLevel {
    public static final double TARGET_LUFS = -18.0;
    /** Highest sample peak after the gain (-1 dBFS). */
    public static final float PEAK = 0.891f;
    /** Most gain applied (+20 dB). */
    public static final double MAX_GAIN = 10.0;

    private VoiceLevel() {
    }

    /** One biquad, direct form I with double state. */
    private static final class Biquad {
        final double b0, b1, b2, a1, a2;
        double x1, x2, y1, y2;

        Biquad(double b0, double b1, double b2, double a1, double a2) {
            this.b0 = b0;
            this.b1 = b1;
            this.b2 = b2;
            this.a1 = a1;
            this.a2 = a2;
        }

        double run(double v) {
            double y = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2;
            x2 = x1;
            x1 = v;
            y2 = y1;
            y1 = y;
            return y;
        }
    }

    /** K-weighting filters for {@code sr} Hz (libebur128's derivation of BS.1770's filters for any rate). */
    private static Biquad[] kWeighting(double sr) {
        // high shelf: about +4 dB above 1.5 kHz
        double f0 = 1681.974450955533, g = 3.999843853973347, q = 0.7071752369554196;
        double k = Math.tan(Math.PI * f0 / sr);
        double vh = Math.pow(10, g / 20), vb = Math.pow(vh, 0.4996667741545416);
        double a0 = 1 + k / q + k * k;
        Biquad shelf = new Biquad((vh + vb * k / q + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0,
                2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0);
        // high pass at about 38 Hz
        f0 = 38.13547087602444;
        q = 0.5003270373238773;
        k = Math.tan(Math.PI * f0 / sr);
        a0 = 1 + k / q + k * k;
        Biquad hp = new Biquad(1, -2, 1, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0);
        return new Biquad[]{shelf, hp};
    }

    private static double lufs(double meanSquare) {
        return -0.691 + 10 * Math.log10(Math.max(meanSquare, 1e-30));
    }

    /** The samples, as floats in [-1, 1]. */
    private interface Samples {
        int length();

        float get(int i);
    }

    private static Samples of(float[] x) {
        return new Samples() {
            public int length() {
                return x.length;
            }

            public float get(int i) {
                return x[i];
            }
        };
    }

    private static Samples of(short[] x) {
        return new Samples() {
            public int length() {
                return x.length;
            }

            public float get(int i) {
                return x[i] / 32768f;
            }
        };
    }

    /** Integrated loudness in LUFS, or NaN when silent or shorter than one block. */
    public static double loudness(float[] x, int sr) {
        return loudness(of(x), sr);
    }

    public static double loudness(short[] x, int sr) {
        return loudness(of(x), sr);
    }

    private static double loudness(Samples x, int sr) {
        int block = sr * 400 / 1000, hop = sr * 100 / 1000;
        if (x.length() < block) return Double.NaN;
        Biquad[] f = kWeighting(sr);
        int hops = x.length() / hop;
        double[] e = new double[hops];
        for (int i = 0, n = hops * hop; i < n; i++) {
            double y = f[1].run(f[0].run(x.get(i)));
            e[i / hop] += y * y;
        }
        int blocks = Math.max(0, hops - 3);
        double[] ms = new double[blocks];
        int gated = 0;
        double sum = 0;
        for (int i = 0; i < blocks; i++) {
            ms[i] = (e[i] + e[i + 1] + e[i + 2] + e[i + 3]) / block;
            if (lufs(ms[i]) > -70) {
                gated++;
                sum += ms[i];
            }
        }
        if (gated == 0) return Double.NaN;
        double rel = lufs(sum / gated) - 10;
        int kept = 0;
        sum = 0;
        for (int i = 0; i < blocks; i++) {
            if (lufs(ms[i]) > -70 && lufs(ms[i]) > rel) {
                kept++;
                sum += ms[i];
            }
        }
        return kept == 0 ? Double.NaN : lufs(sum / kept);
    }

    private static float peak(float[] x) {
        float p = 0;
        for (float v : x) {
            float a = Math.abs(v);
            if (a > p) p = a;
        }
        return p;
    }

    /** The gain (linear) that raises {@code x} towards the target without passing the peak limit; 1 = leave it. */
    public static double gain(float[] x, int sr) {
        double l = loudness(x, sr);
        float peak = peak(x);
        if (Double.isNaN(l) || peak <= 0) return 1;
        double g = Math.min(Math.min(Math.pow(10, (TARGET_LUFS - l) / 20), MAX_GAIN), PEAK / peak);
        return g < 1.06 ? 1 : g;   // under +0.5 dB is not worth a change
    }

    public static double gain(short[] x, int sr) {
        double l = loudness(x, sr);
        int peak = 0;
        for (short v : x) peak = Math.max(peak, Math.abs((int) v));
        if (Double.isNaN(l) || peak == 0) return 1;
        double g = Math.min(Math.min(Math.pow(10, (TARGET_LUFS - l) / 20), MAX_GAIN), PEAK / (peak / 32768.0));
        return g < 1.06 ? 1 : g;
    }

    /** Multiplies in place (rounded, clamped). */
    public static void apply(short[] x, float g) {
        for (int i = 0; i < x.length; i++) {
            float v = x[i] * g;
            x[i] = (short) (v >= 32767f ? 32767 : v <= -32768f ? -32768 : Math.round(v));
        }
    }

    /** The gain the voice detector's copy gets: towards the target, at most +20 dB, peaks may clip (1 = none). */
    public static double detectionGain(short[] x, int sr) {
        double l = loudness(x, sr);
        if (Double.isNaN(l)) return 1;
        double g = Math.min(Math.pow(10, (TARGET_LUFS - l) / 20), MAX_GAIN);
        return g < 1.06 ? 1 : g;
    }

    /** Raises a quiet note in place; returns the gain in dB (0: left as it is). */
    public static double level(float[] x, int sr) {
        double g = gain(x, sr);
        if (g == 1) return 0;
        float gf = (float) g;
        for (int i = 0; i < x.length; i++) x[i] *= gf;
        return 20 * Math.log10(g);
    }

    /**
     * A copy raised towards the target for the voice detector only (clamped, peaks may clip): Silero misses quiet
     * speech, and a microphone without automatic gain records quietly. Returns {@code x} when it needs no gain.
     */
    public static float[] forDetection(float[] x, int sr) {
        double l = loudness(x, sr);
        if (Double.isNaN(l)) return x;
        double g = Math.min(Math.pow(10, (TARGET_LUFS - l) / 20), MAX_GAIN);
        if (g < 1.06) return x;
        float gf = (float) g;
        float[] y = new float[x.length];
        for (int i = 0; i < x.length; i++) y[i] = Math.max(-1f, Math.min(1f, x[i] * gf));
        return y;
    }
}
