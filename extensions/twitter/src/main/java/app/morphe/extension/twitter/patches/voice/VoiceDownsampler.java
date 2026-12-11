/*
 * Copyright (C) 2026 piko <https://github.com/crimera/piko>
 *
 * See the included NOTICE file for GPLv3 §7(b) terms that apply to this code.
 */

package app.morphe.extension.twitter.patches.voice;

/**
 * Streaming windowed-sinc rate change (Hann window, 16 zero crossings, cutoff at 90% of the lower Nyquist),
 * from a table of 256 phases.
 */
public final class VoiceDownsampler {
    private static final int PHASES = 256, ZEROS = 16;
    private final double step;          // input samples per output sample
    private final int half;             // taps on each side
    private final float[] table;        // [PHASES + 1][2 * half]
    private float[] hist = new float[0];
    private int histLen;
    private double pos;                 // next output's position in hist
    private short[] out = new short[0];
    private int outLen;

    public VoiceDownsampler(int from, int to) {
        step = from / (double) to;
        double fc = 0.9 * Math.min(1.0, to / (double) from) / 2;   // cycles per input sample
        half = (int) Math.ceil(ZEROS / (2 * fc));
        table = new float[(PHASES + 1) * 2 * half];
        for (int p = 0; p <= PHASES; p++) {
            double frac = p / (double) PHASES;
            double sum = 0;
            for (int k = 0; k < 2 * half; k++) {
                double x = k - half + 1 - frac;
                double sinc = x == 0 ? 2 * fc : Math.sin(2 * Math.PI * fc * x) / (Math.PI * x);
                double w = Math.abs(x) >= half ? 0 : 0.5 + 0.5 * Math.cos(Math.PI * x / half);
                double v = sinc * w;
                table[p * 2 * half + k] = (float) v;
                sum += v;
            }
            for (int k = 0; k < 2 * half; k++) table[p * 2 * half + k] /= (float) sum;
        }
        hist = new float[4096];
        histLen = half;   // silence before the first sample, which is hist[half]
        pos = half;
    }

    /** Output samples ready and not taken yet. */
    public int ready() {
        return outLen;
    }

    /** Adds input samples; returns how many output samples are ready. */
    public int push(short[] in, int n) {
        if (histLen + n > hist.length) hist = java.util.Arrays.copyOf(hist, Math.max(hist.length * 2, histLen + n));
        for (int i = 0; i < n; i++) hist[histLen + i] = in[i] / 32768f;
        histLen += n;
        int taps = 2 * half;
        while (pos + half < histLen) {
            int base = (int) Math.floor(pos);
            double frac = pos - base;
            int ph = (int) Math.round(frac * PHASES);
            int t0 = ph * taps, start = base - half + 1;
            float s = 0;
            for (int k = 0; k < taps; k++) s += table[t0 + k] * hist[start + k];
            if (outLen == out.length) out = java.util.Arrays.copyOf(out, Math.max(256, out.length * 2));
            out[outLen++] = VoiceEngine.toShort(s);
            pos += step;
        }
        // drop what no future output needs
        int drop = (int) Math.floor(pos) - half;
        if (drop > 0) {
            System.arraycopy(hist, drop, hist, 0, histLen - drop);
            histLen -= drop;
            pos -= drop;
        }
        return outLen;
    }

    /** The first {@code n} ready output samples (removed). */
    public short[] take(int n) {
        short[] r = java.util.Arrays.copyOf(out, n);
        System.arraycopy(out, n, out, 0, outLen - n);
        outLen -= n;
        return r;
    }
}
