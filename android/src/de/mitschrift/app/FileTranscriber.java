package de.mitschrift.app;

import android.annotation.TargetApi;
import android.content.Context;
import android.content.Intent;
import android.media.AudioFormat;
import android.media.MediaCodec;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.speech.RecognitionListener;
import android.speech.RecognizerIntent;
import android.speech.SpeechRecognizer;

import java.io.IOException;
import java.io.OutputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.ArrayList;

/**
 * Wandelt eine Audiodatei (Sprachnachricht, Aufnahme, MP3 …) in Text um.
 * Die Datei wird mit den Android-Decodern zu 16-kHz-Mono entpackt und über eine
 * Pipe an die Offline-Spracherkennung gegeben (geht ab Android 13).
 */
@TargetApi(33)
class FileTranscriber implements RecognitionListener {
    private static final int RATE = 16000;

    private final MainActivity a;
    private final Handler h = new Handler(Looper.getMainLooper());
    private SpeechRecognizer sr;
    private ParcelFileDescriptor readEnd;
    private Thread decoder;
    private volatile boolean running = false;
    private volatile boolean cancelled = false;
    private volatile boolean decodeDone = false;
    private volatile String decodeError = null;
    private boolean gotText = false;
    private String lastPartial = "";
    private String lang = "de-DE";

    FileTranscriber(MainActivity a) { this.a = a; }

    static boolean supported(Context c) {
        if (Build.VERSION.SDK_INT < 33) return false;
        try { return SpeechRecognizer.isOnDeviceRecognitionAvailable(c); }
        catch (Throwable t) { return false; }
    }

    boolean isRunning() { return running; }

    void start(final Uri uri, String name, String lang) {
        if (running) return;
        if (!supported(a)) {
            a.error("Audiodateien gehen hier nicht",
                    Build.VERSION.SDK_INT < 33 ? "Dafür braucht es Android 13 oder neuer."
                            : "Auf diesem Handy fehlt die Offline-Spracherkennung von Google („Speech Services by Google“).");
            return;
        }
        this.lang = lang;
        running = true;
        cancelled = false;
        decodeDone = false;
        decodeError = null;
        gotText = false;
        lastPartial = "";
        a.emit("fileStart", "name", name);

        final ParcelFileDescriptor[] pipe;
        try {
            pipe = ParcelFileDescriptor.createPipe();
        } catch (IOException e) {
            fail("Das hat nicht geklappt", e.getMessage());
            return;
        }
        readEnd = pipe[0];

        sr = SpeechRecognizer.createOnDeviceSpeechRecognizer(a);
        sr.setRecognitionListener(this);
        Intent i = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
        i.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
        i.putExtra(RecognizerIntent.EXTRA_LANGUAGE, lang);
        i.putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true);
        i.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, pipe[0]);
        i.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1);
        i.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT);
        i.putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, RATE);
        i.putExtra(RecognizerIntent.EXTRA_SEGMENTED_SESSION, RecognizerIntent.EXTRA_AUDIO_SOURCE);
        i.putExtra(RecognizerIntent.EXTRA_ENABLE_FORMATTING, RecognizerIntent.FORMATTING_OPTIMIZE_QUALITY);
        try {
            sr.startListening(i);
        } catch (Exception e) {
            closeQuietly(pipe[1]);
            fail("Spracherkennung startet nicht", e.getMessage());
            return;
        }

        decoder = new Thread(new Runnable() {
            public void run() {
                OutputStream out = new ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]);
                try {
                    decode(uri, out);
                } catch (Exception e) {
                    if (!cancelled) decodeError = e.getMessage() == null ? e.toString() : e.getMessage();
                } finally {
                    try { out.close(); } catch (IOException ignored) { }
                    decodeDone = true;
                    if (decodeError != null && !cancelled) {
                        h.post(new Runnable() { public void run() {
                            if (running && !gotText) fail("Die Datei lässt sich nicht lesen",
                                    "Dieses Format kennt das Handy nicht (" + decodeError + ").");
                        } });
                    }
                }
            }
        }, "mitschrift-decoder");
        decoder.start();
    }

    void cancel() {
        if (!running) return;
        cancelled = true;
        try { if (sr != null) sr.cancel(); } catch (Exception ignored) { }
        done(true);
    }

    // ------------------------------------------------------------ Ende
    private void done(boolean wasCancelled) {
        if (!running) return;
        running = false;
        if (!lastPartial.isEmpty()) { a.emit("final", "text", lastPartial); lastPartial = ""; }
        cleanup();
        a.emit("fileDone", "cancelled", wasCancelled);
    }

    private void fail(String title, String msg) {
        running = false;
        cancelled = true;
        cleanup();
        a.error(title, msg);
    }

    private void cleanup() {
        cancelled = true;
        if (sr != null) { try { sr.destroy(); } catch (Exception ignored) { } sr = null; }
        closeQuietly(readEnd);
        readEnd = null;
    }

    private static void closeQuietly(ParcelFileDescriptor p) {
        if (p != null) try { p.close(); } catch (IOException ignored) { }
    }

    // ------------------------------------------------------------ Entpacken + umrechnen auf 16 kHz Mono
    private void decode(Uri uri, OutputStream out) throws Exception {
        MediaExtractor ex = new MediaExtractor();
        MediaCodec codec = null;
        try {
            ex.setDataSource(a, uri, null);
            MediaFormat fmt = null;
            for (int t = 0; t < ex.getTrackCount(); t++) {
                MediaFormat f = ex.getTrackFormat(t);
                String mime = f.getString(MediaFormat.KEY_MIME);
                if (mime != null && mime.startsWith("audio/")) { ex.selectTrack(t); fmt = f; break; }
            }
            if (fmt == null) throw new IOException("keine Tonspur");
            long durUs = fmt.containsKey(MediaFormat.KEY_DURATION) ? fmt.getLong(MediaFormat.KEY_DURATION) : 0;
            int srcRate = fmt.getInteger(MediaFormat.KEY_SAMPLE_RATE);
            int ch = fmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT);
            int enc = AudioFormat.ENCODING_PCM_16BIT;

            codec = MediaCodec.createDecoderByType(fmt.getString(MediaFormat.KEY_MIME));
            codec.configure(fmt, null, null, 0);
            codec.start();

            MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
            boolean inEos = false, outEos = false;
            Resampler rs = new Resampler(srcRate);
            long lastProg = 0;

            while (!outEos && !cancelled) {
                if (!inEos) {
                    int ii = codec.dequeueInputBuffer(10000);
                    if (ii >= 0) {
                        ByteBuffer b = codec.getInputBuffer(ii);
                        int n = ex.readSampleData(b, 0);
                        if (n < 0) {
                            codec.queueInputBuffer(ii, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM);
                            inEos = true;
                        } else {
                            codec.queueInputBuffer(ii, 0, n, ex.getSampleTime(), 0);
                            ex.advance();
                        }
                    }
                }
                int oi = codec.dequeueOutputBuffer(info, 10000);
                if (oi == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    MediaFormat of = codec.getOutputFormat();
                    if (of.containsKey(MediaFormat.KEY_SAMPLE_RATE)) srcRate = of.getInteger(MediaFormat.KEY_SAMPLE_RATE);
                    if (of.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) ch = of.getInteger(MediaFormat.KEY_CHANNEL_COUNT);
                    if (of.containsKey(MediaFormat.KEY_PCM_ENCODING)) enc = of.getInteger(MediaFormat.KEY_PCM_ENCODING);
                    rs.setRate(srcRate);
                } else if (oi >= 0) {
                    ByteBuffer ob = codec.getOutputBuffer(oi);
                    if (ob != null && info.size > 0) {
                        ob.position(info.offset);
                        ob.limit(info.offset + info.size);
                        ob.order(ByteOrder.LITTLE_ENDIAN);
                        float[] mono = toMono(ob, ch, enc);
                        byte[] pcm = rs.process(mono);
                        if (pcm.length > 0) out.write(pcm);   // blockiert, bis die Erkennung nachliest
                    }
                    if (durUs > 0) {
                        long now = System.currentTimeMillis();
                        if (now - lastProg > 300) {
                            lastProg = now;
                            a.emit("progress", "value", Math.min(0.99, info.presentationTimeUs / (double) durUs));
                        }
                    }
                    codec.releaseOutputBuffer(oi, false);
                    if ((info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) outEos = true;
                }
            }
            // Etwas Stille hinten dran, damit das letzte Wort nicht abgeschnitten wird
            if (!cancelled) out.write(new byte[RATE * 2]);
            out.flush();
        } finally {
            if (codec != null) { try { codec.stop(); } catch (Exception ignored) { } codec.release(); }
            ex.release();
        }
    }

    private static float[] toMono(ByteBuffer b, int ch, int enc) {
        if (ch < 1) ch = 1;
        if (enc == AudioFormat.ENCODING_PCM_FLOAT) {
            int frames = b.remaining() / 4 / ch;
            float[] m = new float[frames];
            for (int i = 0; i < frames; i++) {
                float s = 0;
                for (int c = 0; c < ch; c++) s += b.getFloat();
                m[i] = s / ch;
            }
            return m;
        }
        int frames = b.remaining() / 2 / ch;
        float[] m = new float[frames];
        for (int i = 0; i < frames; i++) {
            float s = 0;
            for (int c = 0; c < ch; c++) s += b.getShort() / 32768f;
            m[i] = s / ch;
        }
        return m;
    }

    /** Einfache Umrechnung auf 16 kHz: Tiefpass gegen Verzerrungen, dann lineare Interpolation. */
    private static final class Resampler {
        double step, t = 0;
        float prev = 0, lp1 = 0, lp2 = 0, alpha;

        Resampler(int rate) { setRate(rate); }

        void setRate(int rate) {
            step = rate / (double) RATE;
            double fc = Math.min(7000.0, rate * 0.45);
            alpha = (float) (1 - Math.exp(-2 * Math.PI * fc / rate));
        }

        byte[] process(float[] s) {
            int n = s.length;
            if (n == 0) return new byte[0];
            if (step > 1.05) {
                for (int i = 0; i < n; i++) {
                    lp1 += alpha * (s[i] - lp1);
                    lp2 += alpha * (lp1 - lp2);
                    s[i] = lp2;
                }
            }
            int max = (int) ((n + 2) / step) + 2;
            ByteBuffer out = ByteBuffer.allocate(max * 2).order(ByteOrder.LITTLE_ENDIAN);
            while (true) {
                int i0 = (int) Math.floor(t);
                if (i0 + 1 >= n) break;
                double f = t - i0;
                float x0 = i0 < 0 ? prev : s[i0];
                float x1 = s[i0 + 1];
                float v = (float) (x0 + (x1 - x0) * f);
                if (v > 1f) v = 1f; else if (v < -1f) v = -1f;
                if (out.remaining() < 2) break;
                out.putShort((short) (v * 32767));
                t += step;
            }
            t -= n;
            prev = s[n - 1];
            byte[] r = new byte[out.position()];
            out.flip();
            out.get(r);
            return r;
        }
    }

    // ------------------------------------------------------------ RecognitionListener
    private static String first(Bundle b) {
        if (b == null) return "";
        ArrayList<String> l = b.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION);
        return (l == null || l.isEmpty() || l.get(0) == null) ? "" : l.get(0).trim();
    }

    @Override public void onReadyForSpeech(Bundle params) { }
    @Override public void onBeginningOfSpeech() { }
    @Override public void onRmsChanged(float rmsdB) { }
    @Override public void onBufferReceived(byte[] buffer) { }
    @Override public void onEndOfSpeech() { }
    @Override public void onEvent(int eventType, Bundle params) { }

    @Override
    public void onPartialResults(Bundle b) {
        if (!running) return;
        String t = first(b);
        if (!t.isEmpty()) { lastPartial = t; a.emit("partial", "text", t); }
    }

    @Override
    public void onSegmentResults(Bundle b) {
        if (!running) return;
        String t = first(b);
        if (t.isEmpty()) t = lastPartial;
        lastPartial = "";
        if (!t.isEmpty()) { gotText = true; a.emit("final", "text", t); }
    }

    @Override
    public void onEndOfSegmentedSession() {
        if (!running) return;
        a.emit("progress", "value", 1.0);
        done(false);
    }

    @Override
    public void onResults(Bundle b) {
        if (!running) return;
        String t = first(b);
        if (t.isEmpty()) t = lastPartial;
        lastPartial = "";
        if (!t.isEmpty()) { gotText = true; a.emit("final", "text", t); }
        done(false);
    }

    @Override
    public void onError(int code) {
        if (!running) return;
        if (code == SpeechRecognizer.ERROR_NO_MATCH || code == SpeechRecognizer.ERROR_SPEECH_TIMEOUT) {
            if (gotText || decodeDone) { done(false); return; }
        }
        if (code == 13 /* ERROR_LANGUAGE_UNAVAILABLE */ || code == 12 /* ERROR_LANGUAGE_NOT_SUPPORTED */) {
            boolean asked = false;
            if (code == 13 && sr != null) {
                try {
                    Intent dl = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
                    dl.putExtra(RecognizerIntent.EXTRA_LANGUAGE, lang);
                    sr.triggerModelDownload(dl);
                    asked = true;
                } catch (Throwable ignored) { }
            }
            fail("Sprachpaket fehlt",
                    asked ? "Das Handy lädt jetzt das Offline-Sprachpaket. Warte kurz (WLAN an) und versuche es dann nochmal."
                          : "Für diese Sprache gibt es auf dem Handy keine Offline-Erkennung. Probiere Deutsch oder Englisch.");
            return;
        }
        if (gotText) {
            // Teilweise geschafft – das Erkannte bleibt stehen
            done(false);
            a.emit("toast", "msg", "Erkennung vorzeitig beendet (Code " + code + ")");
            return;
        }
        fail("Umwandeln hat nicht geklappt",
                decodeError != null ? "Die Datei lässt sich nicht lesen (" + decodeError + ")."
                        : "Die Spracherkennung meldet Fehler " + code + ". Bei Sprachnachrichten hilft es oft, sie erst zu speichern und dann hier zu öffnen.");
    }
}
