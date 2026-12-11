/*
 * Copyright (C) 2026 piko <https://github.com/crimera/piko>
 *
 * See the included NOTICE file for GPLv3 §7(b) terms that apply to this code.
 */

package app.morphe.extension.twitter.patches.voicepost;

import static app.morphe.extension.shared.StringRef.str;

import android.Manifest;
import android.app.Activity;
import android.content.Context;
import android.content.ContextWrapper;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.TypedArray;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.drawable.GradientDrawable;
import android.media.AudioFormat;
import android.media.AudioRecord;
import android.media.MediaRecorder;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.AttributeSet;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.widget.ImageButton;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;

import java.io.File;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

import app.morphe.extension.crimera.PikoUtils;
import app.morphe.extension.twitter.Utils;
import app.morphe.extension.twitter.patches.voice.VoiceEngine;
import app.morphe.extension.twitter.patches.voice.VoiceNotes;
import app.morphe.extension.twitter.settings.Settings;

/**
 * Voice posts: X for Android can play audio posts but only the iOS app can make them. The microphone button in the
 * composer starts recording at once, in a bar that takes the place of the composer's buttons (up to 10 minutes). When
 * done, the recording is cleaned like an X Chat note (pauses cut, background noise removed, a quiet voice raised),
 * made into a video like the iOS app's voice posts (the profile picture with circles that move with the voice) and
 * attached to the post as a video, so it is uploaded and posted the normal way. X takes videos up to 2:20 without
 * Premium: a longer result is attached with a note and a button to X's own trimmer.
 */
@SuppressWarnings("unused")
public final class VoicePost {
    private static final String COMPOSER = "com.twitter.composer.ComposerActivity";
    private static final String BRIDGE = "pikoAttachMedia"; // added to the composer by the patch
    private static final String BUTTON_TAG = "piko_voice_post";
    private static final String EXTRA_RECORD = "piko_voice_post_record";
    private static final int RATE = 48_000;
    private static final int MAX_SECONDS = 10 * 60;
    /** X's video limit without Premium. */
    private static final long LIMIT_MS = 140_000;
    private static final long KEEP_MS = 3 * 24 * 60 * 60 * 1000L;
    private static final int BLUE = Color.rgb(29, 155, 240), RED = Color.rgb(244, 33, 46);

    private static Session current;

    private VoicePost() {
    }

    /** Piko settings entry: a new composer, recording at once. */
    public static void show(Context context) {
        try {
            Intent i = new Intent().setClassName(context.getPackageName(), COMPOSER).putExtra(EXTRA_RECORD, true);
            if (activity(context) == null) i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            context.startActivity(i);
        } catch (Throwable t) {
            PikoUtils.logger(t);
            PikoUtils.toast(str("piko_voice_post_error_record"));
        }
    }

    /** Injection point: the composer's footer bar has inflated its buttons. Adds the microphone after GIF. */
    public static void onComposerFooter(View footer) {
        try {
            if (!Boolean.TRUE.equals(Utils.getBooleanPref(Settings.VOICE_POST_BUTTON))) return;
            Context context = footer.getContext();
            View c = footer.findViewById(id(context, "main_buttons_container", "id"));
            if (!(c instanceof ViewGroup)) return;
            ViewGroup container = (ViewGroup) c;
            if (container.findViewWithTag(BUTTON_TAG) != null) return;
            View gallery = container.findViewById(id(context, "gallery", "id"));
            if (gallery == null) return;

            ImageButton button;
            try {
                // The same widget class as its neighbours, so it gets their tint and ripple.
                button = (ImageButton) gallery.getClass().getConstructor(Context.class, AttributeSet.class)
                        .newInstance(gallery.getContext(), null);
            } catch (Throwable t) {
                button = new ImageButton(gallery.getContext());
                button.setBackground(null);
            }
            button.setTag(BUTTON_TAG);
            button.setImageResource(id(context, "ic_vector_microphone_stroke", "drawable"));
            button.setColorFilter(iconColor(gallery), android.graphics.PorterDuff.Mode.SRC_IN);
            button.setContentDescription(str("piko_voice_post_title"));
            if (gallery instanceof ImageView) button.setScaleType(((ImageView) gallery).getScaleType());
            button.setPadding(gallery.getPaddingLeft(), gallery.getPaddingTop(), gallery.getPaddingRight(), gallery.getPaddingBottom());
            View gif = container.findViewById(id(context, "found_media", "id"));
            View after = gif != null ? gif : gallery;
            ViewGroup.LayoutParams lp = after.getLayoutParams();
            button.setLayoutParams(lp instanceof ViewGroup.MarginLayoutParams
                    ? new LinearLayout.LayoutParams((ViewGroup.MarginLayoutParams) lp)
                    : new LinearLayout.LayoutParams(lp.width, lp.height));
            button.setOnClickListener(v -> record(footer));
            container.addView(button, container.indexOfChild(after) + 1);

            // Opened from Piko settings: start right away.
            Activity activity = activity(context);
            if (activity != null && activity.getIntent() != null && activity.getIntent().getBooleanExtra(EXTRA_RECORD, false)) {
                activity.getIntent().removeExtra(EXTRA_RECORD);
                footer.postDelayed(() -> record(footer), 400);
            }
        } catch (Throwable t) {
            PikoUtils.logger(t);
        }
    }

    /** The colour the neighbouring icon is drawn in (its drawable is already themed), so the microphone matches. */
    private static int iconColor(View like) {
        try {
            android.graphics.drawable.Drawable d = ((ImageView) like).getDrawable();
            android.graphics.drawable.Drawable.ConstantState state = d.getConstantState();
            if (state != null) d = state.newDrawable(like.getResources(), like.getContext().getTheme()).mutate();
            Bitmap bmp = Bitmap.createBitmap(32, 32, Bitmap.Config.ARGB_8888);
            d.setBounds(0, 0, 32, 32);
            d.draw(new Canvas(bmp));
            int best = 0;
            for (int y = 0; y < 32; y++) {
                for (int x = 0; x < 32; x++) {
                    int c = bmp.getPixel(x, y);
                    if (Color.alpha(c) > Color.alpha(best)) best = c;
                }
            }
            bmp.recycle();
            if (Color.alpha(best) > 128 && (best & 0xFFFFFF) != 0) return best | 0xFF000000;
        } catch (Throwable ignored) {
        }
        return BLUE;
    }

    private static int id(Context context, String name, String type) {
        return context.getResources().getIdentifier(name, type, context.getPackageName());
    }

    private static Activity activity(Context context) {
        while (context instanceof ContextWrapper) {
            if (context instanceof Activity) return (Activity) context;
            context = ((ContextWrapper) context).getBaseContext();
        }
        return null;
    }

    private static boolean canRecord(Activity activity) {
        return activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED;
    }

    /** The microphone button: recording starts at once (after the permission, the first time). */
    private static void record(View footer) {
        try {
            Activity activity = activity(footer.getContext());
            if (activity == null || current != null) return;
            cleanup(activity);
            if (canRecord(activity)) {
                new Session(activity, footer).begin();
                return;
            }
            activity.requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO}, 0x7650);
            PikoUtils.toast(str("piko_voice_post_permission"));
            // The answer goes to the activity, which this code is not part of: wait for it here.
            Handler main = new Handler(Looper.getMainLooper());
            long until = SystemClock.elapsedRealtime() + 60_000;
            main.postDelayed(new Runnable() {
                @Override
                public void run() {
                    if (activity.isFinishing() || activity.isDestroyed() || current != null) return;
                    if (canRecord(activity)) new Session(activity, footer).begin();
                    else if (SystemClock.elapsedRealtime() < until) main.postDelayed(this, 300);
                }
            }, 300);
        } catch (Throwable t) {
            PikoUtils.logger(t);
            PikoUtils.toast(str("piko_voice_post_error_record"));
        }
    }

    /** Finished clips live in the app's cache (not the gallery); X copies what it attaches. */
    private static File clipDir(Context context) {
        File base = null;
        try {
            base = context.getExternalCacheDir();
        } catch (Throwable ignored) {
        }
        if (base == null) base = context.getCacheDir();
        File dir = new File(base, "voicepost");
        //noinspection ResultOfMethodCallIgnored
        dir.mkdirs();
        return dir;
    }

    private static void cleanup(Context context) {
        try {
            File[] files = clipDir(context).listFiles();
            if (files == null) return;
            long old = System.currentTimeMillis() - KEEP_MS;
            for (File f : files) {
                //noinspection ResultOfMethodCallIgnored
                if (f.isFile() && f.lastModified() < old) f.delete();
            }
        } catch (Throwable ignored) {
        }
    }

    /**
     * Attaches the clip to the post being written: the footer bar's listener is the composer, which the
     * patch gave a bridge to its own "attach this shared media" code.
     */
    private static boolean attach(View footer, Uri uri) {
        try {
            for (Field field : footer.getClass().getDeclaredFields()) {
                if (Modifier.isStatic(field.getModifiers()) || field.getType().isPrimitive()) continue;
                field.setAccessible(true);
                Object value = field.get(footer);
                if (value == null) continue;
                Method bridge;
                try {
                    bridge = value.getClass().getMethod(BRIDGE, Uri.class);
                } catch (NoSuchMethodException e) {
                    continue;
                }
                return Boolean.TRUE.equals(bridge.invoke(value, uri));
            }
        } catch (Throwable t) {
            PikoUtils.logger(t);
        }
        return false;
    }

    private static String format(long ms) {
        long s = ms / 1000;
        return String.format(Locale.US, "%d:%02d", s / 60, s % 60);
    }

    /** The microphone's level, scrolling right to left like X Chat's recorder. */
    private static final class Meter extends View {
        private final float[] levels = new float[200];
        private int count;
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF rect = new RectF();
        private final float bar, gap;

        Meter(Context context, int color) {
            super(context);
            float d = context.getResources().getDisplayMetrics().density;
            bar = 3 * d;
            gap = 2 * d;
            paint.setColor(color);
        }

        void push(float level) {
            levels[count % levels.length] = level;
            count++;
            invalidate();
        }

        @Override
        protected void onDraw(Canvas c) {
            int n = Math.min(count, Math.min(levels.length, (int) (getWidth() / (bar + gap))));
            float mid = getHeight() / 2f, x = getWidth() - bar;
            boolean rtl = getLayoutDirection() == LAYOUT_DIRECTION_RTL;
            for (int i = 0; i < n; i++) {
                float v = levels[(count - 1 - i) % levels.length];
                float h = Math.max(bar, v * getHeight());
                float left = rtl ? getWidth() - x - bar : x;
                rect.set(left, mid - h / 2, left + bar, mid + h / 2);
                c.drawRoundRect(rect, bar / 2, bar / 2, paint);
                x -= bar + gap;
            }
        }
    }

    private static final class Session {
        private final Activity activity;
        private final View footer; // the composer's footer bar (its buttons)
        private final ViewGroup parent;
        private final Handler main = new Handler(Looper.getMainLooper());
        private final float d;
        private final int primary, secondary;
        private LinearLayout bar;
        private View dot;
        private TextView timer, status;
        private Meter meter;
        private ProgressBar spinner;
        private ImageButton done;

        private final List<short[]> blocks = new ArrayList<>();
        private volatile long samples;
        private volatile float level;
        private volatile boolean running, cancelled, stoppedAtMax;
        private Thread recorder;

        Session(Activity activity, View footer) {
            this.activity = activity;
            this.footer = footer;
            this.parent = (ViewGroup) footer.getParent();
            d = activity.getResources().getDisplayMetrics().density;
            TypedArray a = activity.obtainStyledAttributes(new int[]{android.R.attr.textColorPrimary, android.R.attr.textColorSecondary});
            primary = a.getColor(0, Color.GRAY);
            secondary = a.getColor(1, Color.GRAY);
            a.recycle();
        }

        private int dp(float v) {
            return Math.round(v * d);
        }

        private ImageButton icon(String drawable, int color) {
            ImageButton b = new ImageButton(activity);
            b.setImageResource(id(activity, drawable, "drawable"));
            b.setColorFilter(color, android.graphics.PorterDuff.Mode.SRC_IN);
            b.setScaleType(ImageView.ScaleType.CENTER_INSIDE);
            b.setPadding(dp(8), dp(8), dp(8), dp(8));
            TypedValue ripple = new TypedValue();
            activity.getTheme().resolveAttribute(android.R.attr.selectableItemBackgroundBorderless, ripple, true);
            b.setBackgroundResource(ripple.resourceId);
            return b;
        }

        /** The recording bar, in place of the composer's buttons. */
        private void buildBar() {
            bar = new LinearLayout(activity);
            bar.setOrientation(LinearLayout.HORIZONTAL);
            bar.setGravity(Gravity.CENTER_VERTICAL);
            bar.setPadding(dp(8), 0, dp(12), 0);
            bar.setMinimumHeight(Math.max(dp(52), footer.getHeight()));

            ImageButton cancel = icon("ic_vector_close", secondary);
            cancel.setContentDescription(str("piko_voice_post_cancel"));
            cancel.setOnClickListener(v -> cancel());
            bar.addView(cancel, new LinearLayout.LayoutParams(dp(40), dp(40)));

            dot = new View(activity);
            GradientDrawable red = new GradientDrawable();
            red.setShape(GradientDrawable.OVAL);
            red.setColor(RED);
            dot.setBackground(red);
            LinearLayout.LayoutParams dl = new LinearLayout.LayoutParams(dp(10), dp(10));
            dl.setMarginStart(dp(8));
            dl.setMarginEnd(dp(8));
            bar.addView(dot, dl);

            timer = new TextView(activity);
            timer.setTextColor(primary);
            timer.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
            timer.setFontFeatureSettings("tnum");
            timer.setText(format(0));
            bar.addView(timer);

            spinner = new ProgressBar(activity, null, android.R.attr.progressBarStyleSmall);
            spinner.setIndeterminate(true);
            spinner.setVisibility(View.GONE);
            LinearLayout.LayoutParams sl = new LinearLayout.LayoutParams(dp(20), dp(20));
            sl.setMarginStart(dp(8));
            bar.addView(spinner, sl);

            status = new TextView(activity);
            status.setTextColor(secondary);
            status.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
            status.setSingleLine(true);
            status.setEllipsize(android.text.TextUtils.TruncateAt.END);
            status.setVisibility(View.GONE);
            LinearLayout.LayoutParams tl = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
            tl.setMarginStart(dp(12));
            bar.addView(status, tl);

            meter = new Meter(activity, BLUE);
            LinearLayout.LayoutParams ml = new LinearLayout.LayoutParams(0, dp(28), 1);
            ml.setMarginStart(dp(14));
            ml.setMarginEnd(dp(14));
            bar.addView(meter, ml);

            done = icon("ic_vector_checkmark", Color.WHITE);
            GradientDrawable blue = new GradientDrawable();
            blue.setShape(GradientDrawable.OVAL);
            blue.setColor(BLUE);
            done.setBackground(blue);
            done.setContentDescription(str("piko_voice_post_done"));
            done.setOnClickListener(v -> stop());
            bar.addView(done, new LinearLayout.LayoutParams(dp(36), dp(36)));

            bar.addOnAttachStateChangeListener(new View.OnAttachStateChangeListener() {
                @Override
                public void onViewAttachedToWindow(View v) {
                }

                @Override
                public void onViewDetachedFromWindow(View v) {
                    // The composer closed: drop everything.
                    if (bar == v) cancel();
                }
            });
        }

        void begin() {
            if (parent == null) return;
            AudioRecord rec;
            try {
                int min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
                rec = new AudioRecord(MediaRecorder.AudioSource.MIC, RATE, AudioFormat.CHANNEL_IN_MONO,
                        AudioFormat.ENCODING_PCM_16BIT, Math.max(min * 2, RATE / 2 * 2));
                if (rec.getState() != AudioRecord.STATE_INITIALIZED) throw new IllegalStateException("AudioRecord not initialized");
                rec.startRecording();
                if (rec.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) {
                    rec.release();
                    throw new IllegalStateException("microphone busy");
                }
            } catch (Throwable t) {
                PikoUtils.logger(t);
                PikoUtils.toast(str("piko_voice_post_error_record"));
                return;
            }
            current = this;
            buildBar();
            int index = parent.indexOfChild(footer);
            footer.setVisibility(View.GONE);
            parent.addView(bar, index, new ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
            keepScreenOn(true);
            running = true;
            recorder = new Thread(() -> capture(rec), "piko-voice-post-mic");
            recorder.start();
            main.post(tick);
            PikoUtils.logger("voice post: recording at " + rec.getSampleRate() + " Hz");
        }

        /** Reads the microphone in 50 ms pieces into one-second blocks, up to {@link #MAX_SECONDS}. */
        private void capture(AudioRecord rec) {
            short[] buf = new short[RATE / 20];
            short[] block = null;
            int inBlock = 0;
            try {
                while (running) {
                    int n = rec.read(buf, 0, buf.length);
                    if (n < 0) throw new IllegalStateException("AudioRecord.read " + n);
                    int peak = 0;
                    for (int i = 0; i < n; i++) peak = Math.max(peak, Math.abs((int) buf[i]));
                    double db = 20 * Math.log10(peak / 32768.0 + 1e-9);
                    level = (float) Math.max(0, Math.min(1, (db + 50) / 44));
                    int i = 0;
                    while (i < n) {
                        if (block == null || inBlock == block.length) {
                            block = new short[RATE];
                            inBlock = 0;
                            synchronized (blocks) {
                                blocks.add(block);
                            }
                        }
                        int c = Math.min(n - i, block.length - inBlock);
                        System.arraycopy(buf, i, block, inBlock, c);
                        inBlock += c;
                        i += c;
                    }
                    samples += n;
                    if (samples >= (long) MAX_SECONDS * RATE) {
                        stoppedAtMax = true;
                        main.post(this::stop);
                        break;
                    }
                }
            } catch (Throwable t) {
                PikoUtils.logger(t);
                main.post(this::stop);
            } finally {
                try {
                    rec.stop();
                } catch (Throwable ignored) {
                }
                rec.release();
            }
        }

        private final Runnable tick = new Runnable() {
            private int n;

            @Override
            public void run() {
                if (!running) return;
                timer.setText(format(samples * 1000 / RATE));
                meter.push(level);
                dot.setAlpha((n++ / 10) % 2 == 0 ? 1f : 0.25f);
                main.postDelayed(this, 50);
            }
        };

        private void keepScreenOn(boolean on) {
            try {
                if (on) activity.getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                else activity.getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            } catch (Throwable ignored) {
            }
        }

        private void cancel() {
            if (cancelled) return;
            cancelled = true;
            running = false;
            close();
        }

        /** The bar goes, the composer's buttons come back. */
        private void close() {
            main.removeCallbacks(tick);
            keepScreenOn(false);
            if (current == this) current = null;
            View b = bar;
            bar = null;
            if (b != null && b.getParent() == parent) parent.removeView(b);
            footer.setVisibility(View.VISIBLE);
        }

        private void stop() {
            if (!running || cancelled) return;
            running = false;
            main.removeCallbacks(tick);
            long ms = samples * 1000 / RATE;
            if (ms < 1000) {
                PikoUtils.toast(str("piko_voice_post_too_short"));
                cancel();
                return;
            }
            if (stoppedAtMax) PikoUtils.toast(str("piko_voice_post_max"));
            dot.setVisibility(View.GONE);
            meter.setVisibility(View.GONE);
            done.setVisibility(View.GONE);
            spinner.setVisibility(View.VISIBLE);
            status.setVisibility(View.VISIBLE);
            status.setText(str("piko_voice_post_cleaning"));
            timer.setText(format(ms));
            new Thread(this::make, "piko-voice-post").start();
        }

        private void say(String text) {
            main.post(() -> {
                if (status != null && !cancelled) status.setText(text);
            });
        }

        /** Clean-up, audio, video, then into the post. */
        private VoiceEngine.Result result;
        private Bitmap avatar;
        private Uri attached;

        /** The audio as posted made into the clip (audio, then the video), in the app's cache. */
        private File clip(short[] pcm) throws Exception {
            File dir = clipDir(activity);
            long stamp = System.currentTimeMillis();
            File audio = new File(dir, "voice-" + stamp + ".m4a"), video = new File(dir, "card-" + stamp + ".mp4");
            File out = new File(dir, "voice-post-" + stamp + ".mp4");
            try {
                VoiceNotes.encodePost(pcm, RATE, audio);
                if (cancelled) return null;
                String making = str("piko_voice_post_video");
                say(making);
                long us = pcm.length * 1_000_000L / RATE;
                VoiceCard.render(avatar, pcm, RATE, us, video, f -> say(making + " " + Math.round(f * 100) + "%"));
                if (cancelled) return null;
                VoiceCard.mux(video, audio, out);
                PikoUtils.logger("voice post: " + out.getName() + ", " + out.length() + " bytes, " + us / 1000 + " ms; "
                        + VoiceCard.describe(out));
                return out;
            } catch (Throwable t) {
                //noinspection ResultOfMethodCallIgnored
                out.delete();
                throw t;
            } finally {
                //noinspection ResultOfMethodCallIgnored
                audio.delete();
                //noinspection ResultOfMethodCallIgnored
                video.delete();
            }
        }

        /** Clean-up, audio, video, then into the post. */
        private void make() {
            try {
                try {
                    if (recorder != null) recorder.join(3000);
                } catch (InterruptedException ignored) {
                }
                short[] pcm;
                synchronized (blocks) {
                    long total = samples;
                    pcm = new short[(int) total];
                    int o = 0;
                    for (short[] b : blocks) {
                        int c = (int) Math.min(b.length, total - o);
                        if (c <= 0) break;
                        System.arraycopy(b, 0, pcm, o, c);
                        o += c;
                    }
                    blocks.clear();
                }
                if (cancelled) return;
                VoiceEngine.Result r = VoiceNotes.cleanPost(pcm, RATE);
                //noinspection UnusedAssignment
                pcm = null;
                if (cancelled) return;
                avatar = avatar(activity);
                File out = clip(r.pcm);
                if (out == null) return;
                boolean premium = premium(activity);
                long beforeMs = Math.round(r.before * 1000), afterMs = r.pcm.length * 1000L / RATE;
                boolean tooLong = afterMs > LIMIT_MS && !premium;
                result = tooLong ? r : null;   // kept for "first 2:20"
                Uri uri = Uri.fromFile(out);
                main.post(() -> {
                    if (cancelled) return;
                    close();
                    if (!(attach(footer, uri) || deliver(uri))) {
                        PikoUtils.toast(str("piko_voice_post_error_attach"));
                        return;
                    }
                    attached = uri;
                    if (tooLong) tooLong(afterMs);
                    else if (r.cut) PikoUtils.toast(String.format(str("piko_voice_post_ready"), VoiceCard.length(beforeMs), VoiceCard.length(afterMs)));
                });
            } catch (Throwable t) {
                PikoUtils.logger(t);
                main.post(() -> {
                    if (cancelled) return;
                    PikoUtils.toast(str("piko_voice_post_error_prepare"));
                    close();
                });
            }
        }

        /**
         * The first 2:20 of the result, ending at the last pause before 2:20 (else at 2:20, faded out), made into a new
         * clip from the audio as cleaned: unlike X's trimmer, nothing is re-encoded by X (its trimmer re-encodes the
         * sound at 64 kbps).
         */
        static short[] first(VoiceEngine.Result r, long limitMs) {
            int max = (int) ((limitMs - 100) * RATE / 1000), end = max;
            for (double[] seg : r.segments) {
                int at = (int) Math.round(seg[2] * RATE);
                // a join between two kept parts: the end of the earlier one, a pause in the speech
                if (at > 0 && at <= max && at >= max - 30 * RATE) end = at;
            }
            short[] out = java.util.Arrays.copyOf(r.pcm, Math.min(end, r.pcm.length));
            int fade = Math.min(out.length, RATE * 30 / 1000);
            for (int i = 0; i < fade; i++) {
                int k = out.length - fade + i;
                out[k] = (short) Math.round(out[k] * (1f - (i + 1f) / fade));
            }
            return out;
        }

        /** Replaces the attached clip with its first 2:20. */
        private void keepFirst(View note, TextView text) {
            VoiceEngine.Result r = result;
            if (r == null) return;
            result = null;
            text.setText(str("piko_voice_post_video"));
            new Thread(() -> {
                try {
                    short[] pcm = first(r, LIMIT_MS);
                    File out = clip(pcm);
                    if (out == null) return;
                    Uri uri = Uri.fromFile(out);
                    main.post(() -> {
                        parent.removeView(note);
                        View remove = activity.findViewById(id(activity, "dismiss", "id"));
                        if (remove != null && remove.isShown()) remove.performClick();
                        main.postDelayed(() -> {
                            if (attach(footer, uri)) {
                                attached = uri;
                                PikoUtils.toast(String.format(str("piko_voice_post_kept"), VoiceCard.length(pcm.length * 1000L / RATE)));
                            } else {
                                PikoUtils.toast(str("piko_voice_post_error_attach"));
                            }
                        }, 300);
                    });
                } catch (Throwable t) {
                    PikoUtils.logger(t);
                    main.post(() -> {
                        PikoUtils.toast(str("piko_voice_post_error_prepare"));
                        parent.removeView(note);
                    });
                }
            }, "piko-voice-post-trim").start();
        }

        /** A new composer through X's share target, when the clip can't go into this one. */
        private boolean deliver(Uri uri) {
            try {
                activity.startActivity(new Intent(Intent.ACTION_SEND)
                        .setClassName(activity.getPackageName(), COMPOSER)
                        .setType("video/mp4")
                        .putExtra(Intent.EXTRA_STREAM, uri));
                return true;
            } catch (Throwable t) {
                PikoUtils.logger(t);
                return false;
            }
        }

        /** Over 2:20 without Premium: a note above the composer's buttons, with X's trimmer one tap away. */
        private void tooLong(long ms) {
            // the text with a close button, and under it the two ways to fit: the first 2:20 (no re-encoding) or X's trimmer
            LinearLayout note = new LinearLayout(activity);
            note.setOrientation(LinearLayout.VERTICAL);
            note.setPadding(dp(16), dp(8), dp(8), dp(4));
            LinearLayout top = new LinearLayout(activity);
            top.setOrientation(LinearLayout.HORIZONTAL);
            top.setGravity(Gravity.CENTER_VERTICAL);
            TextView text = new TextView(activity);
            text.setTextColor(primary);
            text.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
            text.setText(String.format(str("piko_voice_post_too_long"), VoiceCard.length(Math.max(ms, LIMIT_MS + 1000))));
            top.addView(text, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
            ImageButton close = icon("ic_vector_close", secondary);
            close.setContentDescription(str("piko_voice_post_cancel"));
            close.setOnClickListener(v -> parent.removeView(note));
            top.addView(close, new LinearLayout.LayoutParams(dp(36), dp(36)));
            note.addView(top);

            LinearLayout actions = new LinearLayout(activity);
            actions.setOrientation(LinearLayout.HORIZONTAL);
            actions.setGravity(Gravity.END | Gravity.CENTER_VERTICAL);
            TextView keep = action(str("piko_voice_post_keep_first"));
            TextView trim = action(str("piko_voice_post_trim"));
            keep.setOnClickListener(v -> {
                if (result == null) return;
                actions.setVisibility(View.GONE);
                status = text;
                keepFirst(note, text);
            });
            trim.setOnClickListener(v -> {
                View edit = activity.findViewById(id(activity, "composer_edit_media_button", "id"));
                if (edit != null && edit.isShown()) {
                    edit.performClick();
                    parent.removeView(note);
                }
            });
            if (result != null) actions.addView(keep);
            actions.addView(trim);
            note.addView(actions, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
            parent.addView(note, parent.indexOfChild(footer),
                    new ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        }

        private TextView action(String label) {
            TextView t = new TextView(activity);
            t.setText(label);
            t.setTextColor(BLUE);
            t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
            t.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
            t.setPadding(dp(14), dp(10), dp(14), dp(10));
            TypedValue ripple = new TypedValue();
            activity.getTheme().resolveAttribute(android.R.attr.selectableItemBackground, ripple, true);
            t.setBackgroundResource(ripple.resourceId);
            return t;
        }
    }

    // region account

    /** The signed-in account's row in the app's own database. */
    private static android.database.Cursor me(Context context, android.database.sqlite.SQLiteDatabase[] db, String columns) {
        String id = com.twitter.util.user.UserIdentifier.getCurrent().getStringId();
        File file = null;
        File[] files = context.getDatabasePath("x").getParentFile().listFiles();
        if (files != null) {
            for (File f : files) if (f.getName().matches(id + "-\\d+\\.db")) file = f;
        }
        if (file == null) return null;
        db[0] = android.database.sqlite.SQLiteDatabase.openDatabase(file.getAbsolutePath(), null,
                android.database.sqlite.SQLiteDatabase.OPEN_READONLY);
        android.database.Cursor c = db[0].rawQuery("SELECT " + columns + " FROM users WHERE user_id = ?", new String[]{id});
        if (c.moveToFirst()) return c;
        c.close();
        return null;
    }

    /** Premium (blue check) accounts can post videos longer than 2:20. */
    private static boolean premium(Context context) {
        android.database.sqlite.SQLiteDatabase[] db = new android.database.sqlite.SQLiteDatabase[1];
        try (android.database.Cursor c = me(context, db, "is_blue_verified")) {
            return c != null && c.getInt(0) == 1;
        } catch (Throwable t) {
            PikoUtils.logger(t);
            return false;
        } finally {
            if (db[0] != null) db[0].close();
        }
    }

    /**
     * The signed-in account's profile picture: its address is in the app's own database, the picture
     * comes from X's image server. Null when there is none (the card then shows a microphone).
     */
    private static Bitmap avatar(Context context) {
        android.database.sqlite.SQLiteDatabase[] db = new android.database.sqlite.SQLiteDatabase[1];
        String url = null;
        try (android.database.Cursor c = me(context, db, "image_url")) {
            if (c != null) url = c.getString(0);
        } catch (Throwable t) {
            PikoUtils.logger(t);
        } finally {
            if (db[0] != null) db[0].close();
        }
        if (url == null || !url.startsWith("https://")) return null;
        try {
            url = url.replaceFirst("_(normal|bigger|mini|x96|200x200|reasonably_small)(\\.[A-Za-z]+)$", "_400x400$2");
            java.net.HttpURLConnection http = (java.net.HttpURLConnection) new java.net.URL(url).openConnection();
            http.setConnectTimeout(4000);
            http.setReadTimeout(4000);
            try (java.io.InputStream in = http.getInputStream()) {
                return android.graphics.BitmapFactory.decodeStream(in);
            } finally {
                http.disconnect();
            }
        } catch (Throwable t) {
            PikoUtils.logger(t);
            return null;
        }
    }

    // endregion
}
