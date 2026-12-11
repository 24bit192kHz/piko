/*
 * Copyright (C) 2026 piko <https://github.com/crimera/piko>
 *
 * See the included NOTICE file for GPLv3 §7(b) terms that apply to this code.
 */

package app.morphe.extension.twitter.patches.voicepost;

import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.media.MediaMuxer;
import android.opengl.EGL14;
import android.opengl.EGLConfig;
import android.opengl.EGLContext;
import android.opengl.EGLDisplay;
import android.opengl.EGLExt;
import android.opengl.EGLSurface;
import android.opengl.GLES20;
import android.opengl.GLUtils;
import android.view.Surface;

import java.io.File;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;
import java.util.Locale;

/**
 * The video of a voice post, made like the iOS app's: the profile picture in a circle on a plain colour taken from it,
 * a thin light ring around it, and translucent circles behind it that grow and drift with the voice; the length and a
 * speaker bottom left, "Voice" bottom right. 1280x720 at 30 frames a second, drawn with OpenGL ES straight into the
 * H.264 encoder's input surface.
 */
final class VoiceCard {
    static final int W = 1280, H = 720, FPS = 30;
    private static final float R = 185f;   // the picture's radius (the iOS app's)
    private static final int BLUE = Color.rgb(29, 155, 240);
    private static final int VIDEO_BITRATE = 1_500_000;
    private static final int EGL_RECORDABLE_ANDROID = 0x3142;
    private static final long TIMEOUT_US = 10_000;

    interface Progress {
        void at(float fraction);
    }

    private VoiceCard() {
    }

    // region picture and text

    /** The card's colour: the picture's main hue, toned so white text reads on it. */
    static int background(Bitmap avatar) {
        if (avatar == null) return BLUE;
        Bitmap small = Bitmap.createScaledBitmap(avatar, 32, 32, true);
        float[] weight = new float[24], hue = new float[24], sat = new float[24], val = new float[24];
        float[] hsv = new float[3];
        for (int y = 0; y < 32; y++) {
            for (int x = 0; x < 32; x++) {
                int c = small.getPixel(x, y);
                if (Color.alpha(c) < 128) continue;
                Color.colorToHSV(c, hsv);
                if (hsv[1] < 0.15f || hsv[2] < 0.2f) continue;
                int bin = Math.min(23, (int) (hsv[0] / 15f));
                float w = hsv[1] * hsv[2];
                weight[bin] += w;
                hue[bin] += hsv[0] * w;
                sat[bin] += hsv[1] * w;
                val[bin] += hsv[2] * w;
            }
        }
        int best = 0;
        for (int i = 1; i < 24; i++) if (weight[i] > weight[best]) best = i;
        if (weight[best] < 4f) return Color.rgb(83, 100, 113); // a grey picture
        float w = weight[best];
        return Color.HSVToColor(new float[]{hue[best] / w, Math.max(0.35f, Math.min(0.55f, sat[best] / w)),
                Math.max(0.5f, Math.min(0.7f, val[best] / w))});
    }

    /** The picture as a square texture; without one, a microphone on the card's blue. */
    static Bitmap face(Bitmap avatar) {
        int s = 512;
        Bitmap out = Bitmap.createBitmap(s, s, Bitmap.Config.ARGB_8888);
        Canvas c = new Canvas(out);
        Paint p = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
        if (avatar != null) {
            int side = Math.min(avatar.getWidth(), avatar.getHeight());
            int x = (avatar.getWidth() - side) / 2, y = (avatar.getHeight() - side) / 2;
            c.drawBitmap(avatar, new android.graphics.Rect(x, y, x + side, y + side), new RectF(0, 0, s, s), p);
            return out;
        }
        c.drawColor(BLUE);
        p.setColor(Color.argb(60, 255, 255, 255));
        c.drawRect(0, 0, s, s, p);
        float cx = s / 2f, cy = s / 2f, k = s / 370f;
        p.setColor(Color.WHITE);
        c.drawRoundRect(new RectF(cx - 34 * k, cy - 100 * k, cx + 34 * k, cy + 20 * k), 34 * k, 34 * k, p);
        p.setStyle(Paint.Style.STROKE);
        p.setStrokeWidth(12 * k);
        c.drawArc(new RectF(cx - 60 * k, cy - 70 * k, cx + 60 * k, cy + 56 * k), 0, 180, false, p);
        c.drawLine(cx, cy + 56 * k, cx, cy + 92 * k, p);
        c.drawLine(cx - 34 * k, cy + 92 * k, cx + 34 * k, cy + 92 * k, p);
        return out;
    }

    /** m:ss, whole seconds down, as X's player shows a video's length. */
    static String length(long ms) {
        long s = ms / 1000;
        return String.format(Locale.US, "%d:%02d", s / 60, s % 60);
    }

    /** What stays still: the length and a speaker bottom left, "Voice" bottom right (on a clear frame). */
    static Bitmap overlay(long durationMs) {
        Bitmap bmp = Bitmap.createBitmap(W, H, Bitmap.Config.ARGB_8888);
        Canvas c = new Canvas(bmp);
        Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
        p.setColor(Color.argb(150, 255, 255, 255));
        p.setTextSize(40);
        String length = length(durationMs);
        float base = H - 52;
        c.drawText(length, 40, base, p);
        float x = 40 + p.measureText(length) + 26, y = base - 14;
        p.setStyle(Paint.Style.STROKE);
        p.setStrokeWidth(3);
        p.setStrokeJoin(Paint.Join.ROUND);
        android.graphics.Path speaker = new android.graphics.Path();
        speaker.moveTo(x, y - 7);
        speaker.lineTo(x + 9, y - 7);
        speaker.lineTo(x + 20, y - 17);
        speaker.lineTo(x + 20, y + 17);
        speaker.lineTo(x + 9, y + 7);
        speaker.lineTo(x, y + 7);
        speaker.close();
        c.drawPath(speaker, p);
        c.drawArc(new RectF(x + 12, y - 10, x + 32, y + 10), -50, 100, false, p);
        c.drawArc(new RectF(x + 6, y - 18, x + 42, y + 18), -50, 100, false, p);
        p.setStyle(Paint.Style.FILL);
        p.setTypeface(Typeface.DEFAULT_BOLD);
        p.setTextAlign(Paint.Align.RIGHT);
        c.drawText("Voice", W - 40, base, p);
        return bmp;
    }

    // endregion

    // region motion

    /**
     * How loud each frame is, 0 (quiet, under -48 dBFS) to 1 (-12 dBFS and up), from the audio as posted, then three
     * envelopes for the three circles: each rises fast and falls slowly, at its own pace, so they move apart.
     */
    static float[][] rings(short[] pcm, int rate, int frames) {
        float[][] e = new float[3][frames];
        float[] attack = {0.55f, 0.35f, 0.22f}, release = {0.16f, 0.10f, 0.06f};
        float[] env = new float[3];
        for (int f = 0; f < frames; f++) {
            int a = (int) ((long) f * rate / FPS), b = (int) Math.min(pcm.length, (long) (f + 1) * rate / FPS);
            double sum = 0;
            for (int i = a; i < b; i++) sum += (double) pcm[i] * pcm[i];
            double rms = b > a ? Math.sqrt(sum / (b - a)) / 32768.0 : 0;
            double db = 20 * Math.log10(rms + 1e-9);
            float x = (float) Math.max(0, Math.min(1, (db + 48) / 36));
            for (int k = 0; k < 3; k++) {
                env[k] += (x - env[k]) * (x > env[k] ? attack[k] : release[k]);
                e[k][f] = env[k];
            }
        }
        return e;
    }

    // endregion

    // region drawing

    private static final String VERTEX =
            "attribute vec2 aPos;\n" +
            "void main() { gl_Position = vec4(aPos, 0.0, 1.0); }\n";

    private static final String FRAGMENT =
            "precision highp float;\n" +
            "uniform vec2 uSize;\n" +
            "uniform vec3 uBg;\n" +
            "uniform vec2 uC;\n" +
            "uniform float uR;\n" +
            "uniform vec3 uRing[3];\n" +
            "uniform sampler2D uFace;\n" +
            "uniform sampler2D uText;\n" +
            "float disc(vec2 p, vec2 c, float r) { return clamp(r - length(p - c) + 0.5, 0.0, 1.0); }\n" +
            "void main() {\n" +
            "  vec2 p = vec2(gl_FragCoord.x, uSize.y - gl_FragCoord.y);\n" +
            "  vec3 col = uBg;\n" +
            "  for (int i = 0; i < 3; i++) col = mix(col, vec3(1.0), 0.16 * disc(p, uC + uRing[i].xy, uRing[i].z));\n" +
            "  col = mix(col, vec3(1.0), 0.42 * disc(p, uC, uR + 5.0));\n" +
            "  vec2 uv = (p - uC) / (2.0 * uR) + 0.5;\n" +
            "  col = mix(col, texture2D(uFace, uv).rgb, disc(p, uC, uR));\n" +
            "  vec4 t = texture2D(uText, p / uSize);\n" +   // premultiplied
            "  col = col * (1.0 - t.a) + t.rgb;\n" +
            "  gl_FragColor = vec4(col, 1.0);\n" +
            "}\n";

    private static int shader(int type, String src) {
        int s = GLES20.glCreateShader(type);
        GLES20.glShaderSource(s, src);
        GLES20.glCompileShader(s);
        int[] ok = new int[1];
        GLES20.glGetShaderiv(s, GLES20.GL_COMPILE_STATUS, ok, 0);
        if (ok[0] == 0) throw new IllegalStateException("shader: " + GLES20.glGetShaderInfoLog(s));
        return s;
    }

    private static int texture(Bitmap bmp) {
        int[] t = new int[1];
        GLES20.glGenTextures(1, t, 0);
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, t[0]);
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR);
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR);
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE);
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE);
        GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bmp, 0);
        return t[0];
    }

    // endregion

    /**
     * The video (no sound) for {@code pcm}, the audio as posted: {@code durationUs} long, written to {@code out}. Frames
     * go to the encoder's input surface; with an encoder that can't take one (the old software encoder, which
     * aborts the media server when asked), or if that fails, they are read back and handed over as YUV images.
     */
    static void render(Bitmap avatar, short[] pcm, int rate, long durationUs, File out, Progress progress) throws Exception {
        int frames = (int) Math.max(1, (durationUs * FPS + 999_999) / 1_000_000);
        float[][] env = rings(pcm, rate, frames);
        int bg = background(avatar);
        Bitmap face = face(avatar), text = overlay(durationUs / 1000);
        try {
            MediaCodec codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC);
            boolean surface = !codec.getName().startsWith("OMX.google.");
            try {
                encode(codec, surface, face, text, bg, env, frames, out, progress);
            } catch (Exception e) {
                if (!surface) throw e;
                app.morphe.extension.crimera.PikoUtils.logger("voice post: " + codec.getName() + " from a surface failed (" + e
                        + "), handing it images");
                encode(MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC), false, face, text, bg, env, frames, out, progress);
            }
        } finally {
            face.recycle();
            text.recycle();
        }
    }

    private static void encode(MediaCodec codec, boolean surface, Bitmap face, Bitmap text, int bg, float[][] env, int frames,
                               File out, Progress progress) throws Exception {
        long t0 = System.nanoTime();
        MediaFormat format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, W, H);
        format.setInteger(MediaFormat.KEY_COLOR_FORMAT, surface ? MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface
                : MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible);
        format.setInteger(MediaFormat.KEY_BIT_RATE, VIDEO_BITRATE);
        format.setInteger(MediaFormat.KEY_FRAME_RATE, FPS);
        format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2);
        MediaMuxer muxer = null;
        Surface input = null;
        EGLDisplay dpy = EGL14.EGL_NO_DISPLAY;
        EGLContext ctx = EGL14.EGL_NO_CONTEXT;
        EGLSurface surf = EGL14.EGL_NO_SURFACE;
        int[] track = {-1};
        boolean[] started = {false};
        try {
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE);
            if (surface) input = codec.createInputSurface();
            codec.start();
            muxer = new MediaMuxer(out.getAbsolutePath(), MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4);

            dpy = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY);
            int[] v = new int[2];
            if (!EGL14.eglInitialize(dpy, v, 0, v, 1)) throw new IllegalStateException("eglInitialize");
            int[] attrs = {EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
                    EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
                    surface ? EGL_RECORDABLE_ANDROID : EGL14.EGL_SURFACE_TYPE, surface ? 1 : EGL14.EGL_PBUFFER_BIT, EGL14.EGL_NONE};
            EGLConfig[] cfg = new EGLConfig[1];
            int[] n = new int[1];
            if (!EGL14.eglChooseConfig(dpy, attrs, 0, cfg, 0, 1, n, 0) || n[0] == 0) throw new IllegalStateException("eglChooseConfig");
            ctx = EGL14.eglCreateContext(dpy, cfg[0], EGL14.EGL_NO_CONTEXT, new int[]{EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE}, 0);
            surf = surface ? EGL14.eglCreateWindowSurface(dpy, cfg[0], input, new int[]{EGL14.EGL_NONE}, 0)
                    : EGL14.eglCreatePbufferSurface(dpy, cfg[0], new int[]{EGL14.EGL_WIDTH, W, EGL14.EGL_HEIGHT, H, EGL14.EGL_NONE}, 0);
            if (ctx == EGL14.EGL_NO_CONTEXT || surf == EGL14.EGL_NO_SURFACE) throw new IllegalStateException("egl surface");
            EGL14.eglMakeCurrent(dpy, surf, surf, ctx);

            int prog = GLES20.glCreateProgram();
            GLES20.glAttachShader(prog, shader(GLES20.GL_VERTEX_SHADER, VERTEX));
            GLES20.glAttachShader(prog, shader(GLES20.GL_FRAGMENT_SHADER, FRAGMENT));
            GLES20.glLinkProgram(prog);
            GLES20.glUseProgram(prog);
            FloatBuffer quad = ByteBuffer.allocateDirect(8 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer();
            quad.put(new float[]{-1, -1, 1, -1, -1, 1, 1, 1}).position(0);
            int aPos = GLES20.glGetAttribLocation(prog, "aPos");
            GLES20.glEnableVertexAttribArray(aPos);
            GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, 0, quad);

            GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
            texture(face);
            GLES20.glActiveTexture(GLES20.GL_TEXTURE1);
            texture(text);
            GLES20.glUniform1i(GLES20.glGetUniformLocation(prog, "uFace"), 0);
            GLES20.glUniform1i(GLES20.glGetUniformLocation(prog, "uText"), 1);
            GLES20.glUniform2f(GLES20.glGetUniformLocation(prog, "uSize"), W, H);
            GLES20.glUniform3f(GLES20.glGetUniformLocation(prog, "uBg"),
                    Color.red(bg) / 255f, Color.green(bg) / 255f, Color.blue(bg) / 255f);
            GLES20.glUniform2f(GLES20.glGetUniformLocation(prog, "uC"), W / 2f, H / 2f);
            GLES20.glUniform1f(GLES20.glGetUniformLocation(prog, "uR"), R);
            int uRing = GLES20.glGetUniformLocation(prog, "uRing");
            GLES20.glViewport(0, 0, W, H);

            float[] ring = new float[9];
            ByteBuffer rgba = surface ? null : ByteBuffer.allocateDirect(W * H * 4).order(ByteOrder.nativeOrder());
            byte[] px = surface ? null : new byte[W * H * 4];
            byte[] y = surface ? null : new byte[W * H], u = surface ? null : new byte[W * H / 4], vv = surface ? null : new byte[W * H / 4];
            MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
            for (int f = 0; f < frames; f++) {
                float t = f / (float) FPS;
                for (int k = 0; k < 3; k++) {
                    float e = env[k][f], angle = t * (0.6f + 0.25f * k) + k * 2.094f;
                    ring[3 * k] = (float) Math.cos(angle) * 24f * e;
                    ring[3 * k + 1] = (float) Math.sin(angle) * 24f * e;
                    ring[3 * k + 2] = R + 4f + 34f * e;   // hidden under the light ring when quiet
                }
                // A key frame every 2 s, asked for frame by frame too: some encoders ignore the interval, and X
                // re-encodes a video with key frames further apart than 512 frames.
                if (f > 0 && f % (2 * FPS) == 0) {
                    android.os.Bundle sync = new android.os.Bundle();
                    sync.putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0);
                    codec.setParameters(sync);
                }
                GLES20.glUniform3fv(uRing, 3, ring, 0);
                GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4);
                long pts = f * 1_000_000L / FPS;
                if (surface) {
                    EGLExt.eglPresentationTimeANDROID(dpy, surf, pts * 1000);
                    EGL14.eglSwapBuffers(dpy, surf);
                } else {
                    rgba.clear();
                    GLES20.glReadPixels(0, 0, W, H, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, rgba);
                    rgba.get(px);
                    yuv(px, y, u, vv);
                    int in;
                    while ((in = codec.dequeueInputBuffer(TIMEOUT_US)) < 0) drain(codec, muxer, info, track, started, false);
                    android.media.Image img = codec.getInputImage(in);
                    if (img == null) throw new IllegalStateException("encoder has no image input");
                    fill(img, y, u, vv);
                    codec.queueInputBuffer(in, 0, W * H * 3 / 2, pts, 0);
                }
                drain(codec, muxer, info, track, started, false);
                if (progress != null && (f & 15) == 0) progress.at(f / (float) frames);
            }
            if (surface) {
                codec.signalEndOfInputStream();
            } else {
                int in;
                while ((in = codec.dequeueInputBuffer(TIMEOUT_US)) < 0) drain(codec, muxer, info, track, started, false);
                codec.queueInputBuffer(in, 0, 0, frames * 1_000_000L / FPS, MediaCodec.BUFFER_FLAG_END_OF_STREAM);
            }
            drain(codec, muxer, info, track, started, true);
            muxer.stop();
            app.morphe.extension.crimera.PikoUtils.logger("voice post: video " + frames + " frames by " + codec.getName()
                    + (surface ? " from a surface" : " from images") + " in " + (System.nanoTime() - t0) / 1_000_000 + " ms");
        } finally {
            if (dpy != EGL14.EGL_NO_DISPLAY) {
                EGL14.eglMakeCurrent(dpy, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT);
                if (surf != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(dpy, surf);
                if (ctx != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(dpy, ctx);
                EGL14.eglReleaseThread();
                EGL14.eglTerminate(dpy);
            }
            try {
                codec.stop();
            } catch (Throwable ignored) {
            }
            codec.release();
            if (input != null) input.release();
            if (muxer != null) {
                try {
                    muxer.release();
                } catch (Throwable ignored) {
                }
            }
        }
    }

    /** RGBA rows read back from GL (bottom row first) to I420, BT.601 limited range like the encoder expects. */
    private static void yuv(byte[] px, byte[] y, byte[] u, byte[] v) {
        for (int j = 0; j < H; j++) {
            int src = (H - 1 - j) * W * 4, row = j * W;
            boolean even = (j & 1) == 0;
            for (int i = 0; i < W; i++, src += 4) {
                int r = px[src] & 255, g = px[src + 1] & 255, b = px[src + 2] & 255;
                y[row + i] = (byte) (((66 * r + 129 * g + 25 * b + 128) >> 8) + 16);
                if (even && (i & 1) == 0) {
                    int k = (j >> 1) * (W >> 1) + (i >> 1);
                    u[k] = (byte) (((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128);
                    v[k] = (byte) (((112 * r - 94 * g - 18 * b + 128) >> 8) + 128);
                }
            }
        }
    }

    private static void fill(android.media.Image img, byte[] y, byte[] u, byte[] v) {
        android.media.Image.Plane[] planes = img.getPlanes();
        byte[][] src = {y, u, v};
        for (int p = 0; p < 3; p++) {
            int w = p == 0 ? W : W / 2, h = p == 0 ? H : H / 2;
            ByteBuffer buf = planes[p].getBuffer();
            int row = planes[p].getRowStride(), pix = planes[p].getPixelStride();
            for (int j = 0; j < h; j++) {
                int base = j * row;
                if (pix == 1) {
                    buf.position(base);
                    buf.put(src[p], j * w, w);
                } else {
                    for (int i = 0; i < w; i++) buf.put(base + i * pix, src[p][j * w + i]);
                }
            }
        }
    }

    private static void drain(MediaCodec codec, MediaMuxer muxer, MediaCodec.BufferInfo info, int[] track, boolean[] started,
                              boolean end) {
        while (true) {
            int o = codec.dequeueOutputBuffer(info, end ? TIMEOUT_US : 0);
            if (o == MediaCodec.INFO_TRY_AGAIN_LATER) {
                if (!end) return;
                continue;
            }
            if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                track[0] = muxer.addTrack(codec.getOutputFormat());
                muxer.start();
                started[0] = true;
            } else if (o >= 0) {
                ByteBuffer buf = codec.getOutputBuffer(o);
                if ((info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) info.size = 0;
                if (info.size > 0 && buf != null && started[0]) {
                    buf.position(info.offset).limit(info.offset + info.size);
                    muxer.writeSampleData(track[0], buf, info);
                }
                codec.releaseOutputBuffer(o, false);
                if ((info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) return;
            }
        }
    }

    /** The video and the audio in one MP4, interleaved by time. */
    static void mux(File video, File audio, File out) throws Exception {
        MediaExtractor ve = new MediaExtractor(), ae = new MediaExtractor();
        MediaMuxer muxer = new MediaMuxer(out.getAbsolutePath(), MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4);
        try {
            ve.setDataSource(video.getAbsolutePath());
            ae.setDataSource(audio.getAbsolutePath());
            int vt = track(ve, "video/"), at = track(ae, "audio/");
            ve.selectTrack(vt);
            ae.selectTrack(at);
            // With a bitrate the muxer writes a btrt box, which is what Android's extractor reads it back from: X copies
            // a video only when it knows its bitrate (else it re-encodes it, and the sound with it, on the phone).
            MediaFormat vf = ve.getTrackFormat(vt), af = ae.getTrackFormat(at);
            if (!vf.containsKey(MediaFormat.KEY_BIT_RATE)) vf.setInteger(MediaFormat.KEY_BIT_RATE, bitrate(video, vf));
            if (!af.containsKey(MediaFormat.KEY_BIT_RATE)) af.setInteger(MediaFormat.KEY_BIT_RATE, bitrate(audio, af));
            int mv = muxer.addTrack(vf);
            int ma = muxer.addTrack(af);
            muxer.start();
            ByteBuffer buf = ByteBuffer.allocate(1 << 20);
            MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
            boolean vDone = false, aDone = false;
            java.util.Map<Long, Long> perSecond = new java.util.HashMap<>();
            long videoBytes = 0, lastUs = 0;
            while (!vDone || !aDone) {
                long vts = vDone ? Long.MAX_VALUE : ve.getSampleTime();
                long ats = aDone ? Long.MAX_VALUE : ae.getSampleTime();
                if (vts < 0) {
                    vDone = true;
                    continue;
                }
                if (ats < 0) {
                    aDone = true;
                    continue;
                }
                boolean useVideo = vts <= ats;
                MediaExtractor ex = useVideo ? ve : ae;
                info.offset = 0;
                info.size = ex.readSampleData(buf, 0);
                if (info.size < 0) {
                    if (useVideo) vDone = true;
                    else aDone = true;
                    continue;
                }
                info.presentationTimeUs = ex.getSampleTime();
                info.flags = (ex.getSampleFlags() & MediaExtractor.SAMPLE_FLAG_SYNC) != 0 ? MediaCodec.BUFFER_FLAG_KEY_FRAME : 0;
                muxer.writeSampleData(useVideo ? mv : ma, buf, info);
                if (useVideo) {
                    perSecond.merge(info.presentationTimeUs / 1_000_000L, (long) info.size, Long::sum);
                    videoBytes += info.size;
                    lastUs = Math.max(lastUs, info.presentationTimeUs);
                }
                ex.advance();
            }
            muxer.stop();
            long max = 0;
            for (long v : perSecond.values()) max = Math.max(max, v * 8);
            int avg = (int) (videoBytes * 8L * 1_000_000L / Math.max(1, lastUs + 1_000_000L / FPS));
            try {
                addBitrate(out, avg, (int) Math.min(Integer.MAX_VALUE, Math.max(max, avg)));
            } catch (Throwable t) {
                app.morphe.extension.crimera.PikoUtils.logger(t);
            }
        } finally {
            ve.release();
            ae.release();
            try {
                muxer.release();
            } catch (Throwable ignored) {
            }
        }
    }

    private static int u32(byte[] b, int o) {
        return ((b[o] & 255) << 24) | ((b[o + 1] & 255) << 16) | ((b[o + 2] & 255) << 8) | (b[o + 3] & 255);
    }

    private static void put32(byte[] b, int o, int v) {
        b[o] = (byte) (v >>> 24);
        b[o + 1] = (byte) (v >>> 16);
        b[o + 2] = (byte) (v >>> 8);
        b[o + 3] = (byte) v;
    }

    private static String type(byte[] b, int o) {
        return new String(b, o + 4, 4, java.nio.charset.StandardCharsets.ISO_8859_1);
    }

    /** The child box of {@code type} in [{@code from}, {@code to}), or -1. */
    private static int child(byte[] b, int from, int to, String type) {
        for (int o = from; o + 8 <= to; ) {
            int size = u32(b, o);
            if (size < 8 || o + size > to) return -1;
            if (type(b, o).equals(type)) return o;
            o += size;
        }
        return -1;
    }

    /**
     * Writes the video's bitrate into the MP4 (a btrt box in its avc1 sample entry), as camera recordings have it:
     * Android's extractor reads a video's bitrate only from there, and X re-encodes a video whose bitrate it can't
     * read. Only for a file whose moov comes last (as MediaMuxer writes it): no sample moves.
     */
    static void addBitrate(File f, int avg, int max) throws java.io.IOException {
        try (java.io.RandomAccessFile raf = new java.io.RandomAccessFile(f, "rw")) {
            long len = raf.length(), o = 0, moovAt = -1;
            int moovSize = 0;
            byte[] h = new byte[8];
            while (o + 8 <= len) {
                raf.seek(o);
                raf.readFully(h);
                long size = u32(h, 0) & 0xFFFFFFFFL;
                if (size == 1) {   // a 64-bit size follows (MediaMuxer writes mdat so)
                    byte[] big = new byte[8];
                    raf.readFully(big);
                    size = ((u32(big, 0) & 0xFFFFFFFFL) << 32) | (u32(big, 4) & 0xFFFFFFFFL);
                }
                if (size < 8) return;   // a size up to the end: leave the file as it is
                if (type(h, 0).equals("moov")) {
                    moovAt = o;
                    moovSize = (int) size;
                }
                o += size;
            }
            if (moovAt < 0 || moovAt + moovSize != len) return;
            byte[] m = new byte[moovSize];
            raf.seek(moovAt);
            raf.readFully(m);
            for (int trak = 8; (trak = child(m, trak, moovSize, "trak")) >= 0; trak += u32(m, trak)) {
                int[] path = new int[7];
                path[0] = 0;
                path[1] = trak;
                path[2] = child(m, trak + 8, trak + u32(m, trak), "mdia");
                if (path[2] < 0) continue;
                path[3] = child(m, path[2] + 8, path[2] + u32(m, path[2]), "minf");
                if (path[3] < 0) continue;
                path[4] = child(m, path[3] + 8, path[3] + u32(m, path[3]), "stbl");
                if (path[4] < 0) continue;
                path[5] = child(m, path[4] + 8, path[4] + u32(m, path[4]), "stsd");
                if (path[5] < 0) continue;
                path[6] = child(m, path[5] + 16, path[5] + u32(m, path[5]), "avc1");
                if (path[6] < 0) continue;
                int entry = path[6], end = entry + u32(m, entry);
                if (child(m, entry + 86, end, "btrt") >= 0) return;
                byte[] btrt = new byte[20];
                put32(btrt, 0, 20);
                btrt[4] = 'b';
                btrt[5] = 't';
                btrt[6] = 'r';
                btrt[7] = 't';
                put32(btrt, 8, 0);
                put32(btrt, 12, max);
                put32(btrt, 16, avg);
                byte[] out = new byte[moovSize + 20];
                System.arraycopy(m, 0, out, 0, end);
                System.arraycopy(btrt, 0, out, end, 20);
                System.arraycopy(m, end, out, end + 20, moovSize - end);
                for (int p : path) put32(out, p, u32(out, p) + 20);
                raf.seek(moovAt);
                raf.write(out);
                return;
            }
        }
    }

    /** A track's average bitrate from the file's size and length (each input file holds one track). */
    private static int bitrate(File f, MediaFormat format) {
        long us = format.containsKey(MediaFormat.KEY_DURATION) ? format.getLong(MediaFormat.KEY_DURATION) : 0;
        if (us <= 0) return 1_000_000;
        return (int) Math.min(Integer.MAX_VALUE, f.length() * 8L * 1_000_000L / us);
    }

    /** What Android's extractor (which X uses to decide) reads back from the finished clip. */
    static String describe(File f) {
        MediaExtractor ex = new MediaExtractor();
        try {
            ex.setDataSource(f.getAbsolutePath());
            StringBuilder b = new StringBuilder();
            for (int i = 0; i < ex.getTrackCount(); i++) {
                MediaFormat m = ex.getTrackFormat(i);
                b.append(i == 0 ? "" : "; ").append(m.getString(MediaFormat.KEY_MIME)).append(" bitrate ")
                        .append(m.containsKey(MediaFormat.KEY_BIT_RATE) ? m.getInteger(MediaFormat.KEY_BIT_RATE) : -1);
            }
            return b.toString();
        } catch (Throwable t) {
            return t.toString();
        } finally {
            ex.release();
        }
    }

    private static int track(MediaExtractor ex, String prefix) {
        for (int i = 0; i < ex.getTrackCount(); i++) {
            String mime = ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME);
            if (mime != null && mime.startsWith(prefix)) return i;
        }
        throw new IllegalStateException("no " + prefix + " track");
    }
}
