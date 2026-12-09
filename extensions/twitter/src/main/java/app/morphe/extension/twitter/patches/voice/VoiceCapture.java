/*
 * Copyright (C) 2026 piko <https://github.com/crimera/piko>
 *
 * See the included NOTICE file for GPLv3 §7(b) terms that apply to this code.
 */

package app.morphe.extension.twitter.patches.voice;

import android.media.AudioFormat;
import android.media.AudioRecord;
import android.os.SystemClock;

import java.util.ArrayList;
import java.util.List;

import app.morphe.extension.crimera.PikoUtils;
import app.morphe.extension.twitter.Utils;
import app.morphe.extension.twitter.settings.Settings;

/**
 * X Chat's microphone (the patch makes X's voice note recorder create this instead of its {@code AudioRecord}): the
 * microphone is read at 48 kHz and that copy kept for the clean-up ({@link VoiceNotes#onRecorded}), while X gets the
 * same sound at the 22050 Hz it asked for (low-passed, so its own recording, level meter and fallback file are as
 * before). X's own rate is 22050 Hz, 11 kHz of bandwidth; the copy keeps all of it for DeepFilterNet3 (a 48 kHz
 * network) and the 48 kHz note sent.
 */
@SuppressWarnings("unused")
public final class VoiceCapture extends AudioRecord {
    public static final int RATE = 48000;
    /** Longest take kept (X Chat notes are sent as recorded past {@link VoiceNotes}' own limit anyway). */
    private static final int MAX_SECONDS = 10 * 60;
    private static final int BLOCK = RATE;   // one second per block

    /** A finished recording at {@link #RATE}. */
    static final class Take {
        final short[] pcm;
        final long stoppedAt;

        Take(short[] pcm, long stoppedAt) {
            this.pcm = pcm;
            this.stoppedAt = stoppedAt;
        }
    }

    private static volatile Take last;

    private final int xRate;
    private final boolean hq;
    private final List<short[]> blocks = new ArrayList<>();
    private int inBlock = BLOCK;
    private long total;
    private final VoiceDownsampler down;
    private short[] tmp = new short[0];
    private boolean finished;

    private static boolean wanted() {
        try {
            return Boolean.TRUE.equals(Utils.getBooleanPref(Settings.VOICE_NOTE_CUT_SENT))
                    || Boolean.TRUE.equals(Utils.getBooleanPref(Settings.VOICE_NOTE_DENOISE));
        } catch (Throwable t) {
            return false;
        }
    }

    private static int pick(int rate, int channel, int format) {
        try {
            if (rate < RATE && channel == AudioFormat.CHANNEL_IN_MONO && format == AudioFormat.ENCODING_PCM_16BIT
                    && wanted() && AudioRecord.getMinBufferSize(RATE, channel, format) > 0) return RATE;
        } catch (Throwable ignored) {
        }
        return rate;
    }

    private static int buffer(int rate, int channel, int format, int size) {
        int r = pick(rate, channel, format);
        if (r == rate) return size;
        return Math.max(AudioRecord.getMinBufferSize(r, channel, format) * 2, (int) ((long) size * r / rate));
    }

    /** X's constructor call ({@code new AudioRecord(source, 22050, mono, PCM 16, size)}) lands here. */
    public VoiceCapture(int source, int rate, int channel, int format, int size) {
        super(source, pick(rate, channel, format), channel, format, buffer(rate, channel, format, size));
        xRate = rate;
        hq = getSampleRate() == RATE && rate != RATE && getState() == STATE_INITIALIZED;
        down = hq ? new VoiceDownsampler(RATE, rate) : null;
        if (hq) last = null;
    }

    @Override
    public void startRecording() throws IllegalStateException {
        super.startRecording();
        if (hq) PikoUtils.logger("voice note: recording at " + RATE + " Hz for the clean-up, X gets " + xRate + " Hz");
    }

    /** X reads 16-bit samples at its own rate: the microphone is read at 48 kHz, kept, and handed down. */
    @Override
    public int read(byte[] data, int offset, int size) {
        if (!hq) return super.read(data, offset, size);
        int want = size / 2;
        int need = Math.max(1, (int) Math.ceil((want - down.ready()) * (double) RATE / xRate));
        if (tmp.length < need) tmp = new short[need];
        int got = super.read(tmp, 0, need);
        if (got < 0) return got;
        keep(tmp, got);
        int n = down.push(tmp, got);
        n = Math.min(n, want);
        short[] o = down.take(n);
        for (int i = 0; i < n; i++) {
            data[offset + 2 * i] = (byte) o[i];
            data[offset + 2 * i + 1] = (byte) (o[i] >> 8);
        }
        return n * 2;
    }

    private void keep(short[] s, int n) {
        if (total + n > (long) MAX_SECONDS * RATE) return;
        int i = 0;
        while (i < n) {
            if (inBlock == BLOCK) {
                blocks.add(new short[BLOCK]);
                inBlock = 0;
            }
            int c = Math.min(n - i, BLOCK - inBlock);
            System.arraycopy(s, i, blocks.get(blocks.size() - 1), inBlock, c);
            inBlock += c;
            i += c;
        }
        total += n;
    }

    private synchronized void finish() {
        if (!hq || finished) return;
        finished = true;
        short[] pcm = new short[(int) total];
        int o = 0;
        for (short[] b : blocks) {
            int c = (int) Math.min(b.length, total - o);
            System.arraycopy(b, 0, pcm, o, c);
            o += c;
        }
        blocks.clear();
        last = new Take(pcm, SystemClock.elapsedRealtime());
    }

    @Override
    public void stop() throws IllegalStateException {
        try {
            super.stop();
        } finally {
            finish();
        }
    }

    @Override
    public void release() {
        finish();
        super.release();
    }

    /**
     * The 48 kHz copy of the recording X just finished, if it is this one ({@code recordedMs} long, stopped in the last
     * 30 s); handed out once.
     */
    static short[] takeFor(long recordedMs) {
        Take t = last;
        if (t == null) return null;
        long age = SystemClock.elapsedRealtime() - t.stoppedAt;
        long ms = t.pcm.length * 1000L / RATE;
        if (age > 30_000 || Math.abs(ms - recordedMs) > 1500) {
            PikoUtils.logger("voice note: 48 kHz copy not used (" + ms + " ms vs " + recordedMs + " ms, " + age + " ms old)");
            return null;
        }
        last = null;
        return t.pcm;
    }
}
