package de.mitschrift.app;

import android.content.Context;
import android.content.Intent;
import android.media.AudioManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.speech.RecognitionListener;
import android.speech.RecognizerIntent;
import android.speech.SpeechRecognizer;

import java.util.ArrayList;

/**
 * Fortlaufendes Diktat: Die Android-Spracherkennung hört nach jeder Pause auf,
 * deshalb wird sie nach jedem Ergebnis gleich wieder gestartet, bis man "Stopp" drückt.
 */
class LiveDictation implements RecognitionListener {
    private final MainActivity a;
    private final Handler h = new Handler(Looper.getMainLooper());
    private SpeechRecognizer sr;
    private boolean running = false;     // Nutzer will diktieren
    private boolean finishing = false;   // Stopp gedrückt, warte auf letzte Wörter
    private String lang = "de-DE";
    private boolean offline = true;
    private String lastPartial = "";
    private int errorsInRow = 0;
    private long lastLevel = 0;

    LiveDictation(MainActivity a) { this.a = a; }

    // ------------------------------------------------------------ Piepton stumm schalten
    // Die Google-Erkennung piept bei jedem (Neu-)Start. Während des Diktats werden die
    // Tonkanäle, über die sie piept, stummgeschaltet und danach genau so wiederhergestellt.
    private static final int[] BEEP_STREAMS = {AudioManager.STREAM_MUSIC, AudioManager.STREAM_SYSTEM, AudioManager.STREAM_NOTIFICATION};
    private final boolean[] mutedByUs = new boolean[BEEP_STREAMS.length];

    private void muteBeep(boolean mute) {
        AudioManager am = (AudioManager) a.getSystemService(Context.AUDIO_SERVICE);
        if (am == null) return;
        for (int k = 0; k < BEEP_STREAMS.length; k++) {
            try {
                if (mute) {
                    if (!mutedByUs[k] && !am.isStreamMute(BEEP_STREAMS[k])) {
                        am.adjustStreamVolume(BEEP_STREAMS[k], AudioManager.ADJUST_MUTE, 0);
                        mutedByUs[k] = true;
                    }
                } else if (mutedByUs[k]) {
                    am.adjustStreamVolume(BEEP_STREAMS[k], AudioManager.ADJUST_UNMUTE, 0);
                    mutedByUs[k] = false;
                }
            } catch (Exception ignored) { } // z. B. bei „Bitte nicht stören“ – dann eben mit Piep
        }
    }

    boolean isRunning() { return running || finishing; }

    void start(String lang, boolean offline) {
        if (running) return;
        if (!SpeechRecognizer.isRecognitionAvailable(a)) {
            a.error("Keine Spracherkennung gefunden",
                    "Bitte die Google-App bzw. „Speech Services by Google“ aus dem Play Store installieren.");
            return;
        }
        this.lang = lang;
        this.offline = offline;
        running = true;
        finishing = false;
        errorsInRow = 0;
        lastPartial = "";
        muteBeep(true);
        create();
        listen();
        a.state("listening", null, null);
    }

    void stop() {
        if (!running) return;
        running = false;
        finishing = true;
        try { sr.stopListening(); } catch (Exception ignored) { }
        // Falls die Erkennung nicht mehr antwortet: nach kurzer Zeit selbst beenden
        h.postDelayed(new Runnable() {
            public void run() { if (finishing) finish(); }
        }, 2500);
    }

    void destroy() {
        muteBeep(false);
        running = false;
        finishing = false;
        h.removeCallbacksAndMessages(null);
        if (sr != null) { try { sr.destroy(); } catch (Exception ignored) { } sr = null; }
    }

    private void create() {
        if (sr != null) { try { sr.destroy(); } catch (Exception ignored) { } }
        sr = SpeechRecognizer.createSpeechRecognizer(a);
        sr.setRecognitionListener(this);
    }

    private void listen() {
        if (!running || sr == null) return;
        Intent i = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
        i.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
        i.putExtra(RecognizerIntent.EXTRA_LANGUAGE, lang);
        i.putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, lang);
        i.putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true);
        i.putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, offline);
        i.putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, a.getPackageName());
        i.putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1);
        // Längere Denkpausen erlauben (nicht jede Erkennung beachtet das)
        i.putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 4000L);
        i.putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, 3000L);
        i.putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS, 15000L);
        if (Build.VERSION.SDK_INT >= 33) {
            // Satzzeichen und Großschreibung, wo die Erkennung das kann
            i.putExtra(RecognizerIntent.EXTRA_ENABLE_FORMATTING, RecognizerIntent.FORMATTING_OPTIMIZE_QUALITY);
        }
        try {
            sr.startListening(i);
        } catch (Exception e) {
            running = false;
            finish();
            a.error("Spracherkennung startet nicht", e.getMessage());
        }
    }

    private void again(long delay, final boolean recreate) {
        h.postDelayed(new Runnable() {
            public void run() {
                if (!running) return;
                if (recreate) create();
                listen();
            }
        }, delay);
    }

    private void finish() {
        if (!lastPartial.isEmpty()) { a.emit("final", "text", lastPartial); lastPartial = ""; }
        finishing = false;
        running = false;
        if (sr != null) { try { sr.destroy(); } catch (Exception ignored) { } sr = null; }
        // kurz warten, damit auch der Schluss-Piep noch stumm bleibt
        h.postDelayed(new Runnable() { public void run() { if (!running) muteBeep(false); } }, 600);
        a.state("idle", null, null);
    }

    private static String first(Bundle b) {
        if (b == null) return "";
        ArrayList<String> l = b.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION);
        return (l == null || l.isEmpty() || l.get(0) == null) ? "" : l.get(0).trim();
    }

    // ------------------------------------------------------------ RecognitionListener
    @Override public void onReadyForSpeech(Bundle params) { }
    @Override public void onBeginningOfSpeech() { }
    @Override public void onBufferReceived(byte[] buffer) { }
    @Override public void onEndOfSpeech() { }
    @Override public void onEvent(int eventType, Bundle params) { }

    @Override
    public void onRmsChanged(float rmsdB) {
        long now = System.currentTimeMillis();
        if (now - lastLevel < 90) return;
        lastLevel = now;
        float v = Math.max(0f, Math.min(1f, (rmsdB + 2f) / 12f));
        a.emit("level", "value", (double) v);
    }

    @Override
    public void onPartialResults(Bundle b) {
        String t = first(b);
        if (!t.isEmpty()) { lastPartial = t; a.emit("partial", "text", t); }
    }

    @Override
    public void onResults(Bundle b) {
        String t = first(b);
        if (t.isEmpty()) t = lastPartial;
        lastPartial = "";
        if (!t.isEmpty()) { a.emit("final", "text", t); errorsInRow = 0; }
        if (running) again(50, false);
        else finish();
    }

    @Override
    public void onError(int code) {
        if (!lastPartial.isEmpty()) { a.emit("final", "text", lastPartial); lastPartial = ""; }
        if (!running) { finish(); return; }
        switch (code) {
            case SpeechRecognizer.ERROR_NO_MATCH:
            case SpeechRecognizer.ERROR_SPEECH_TIMEOUT:
                again(50, false);                      // nur Stille – weiter zuhören
                return;
            case SpeechRecognizer.ERROR_RECOGNIZER_BUSY:
            case SpeechRecognizer.ERROR_CLIENT:
                if (++errorsInRow > 6) break;
                again(300, true);
                return;
            case SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS:
                running = false; finish();
                a.error("Kein Mikrofon-Zugriff", "Erlaube das Mikrofon in den Einstellungen → Apps → Mitschrift → Berechtigungen.");
                return;
            case SpeechRecognizer.ERROR_NETWORK:
            case SpeechRecognizer.ERROR_NETWORK_TIMEOUT:
            case SpeechRecognizer.ERROR_SERVER:
                if (++errorsInRow >= 3) {
                    running = false; finish();
                    a.error("Keine Verbindung",
                            "Ohne Internet braucht das Handy die Offline-Sprache: Einstellungen → Google → Spracheingabe → Offline-Spracherkennung → Deutsch laden.");
                    return;
                }
                again(600, true);
                return;
            case 12: // ERROR_LANGUAGE_NOT_SUPPORTED
            case 13: // ERROR_LANGUAGE_UNAVAILABLE
                running = false; finish();
                a.error("Sprache nicht verfügbar",
                        "Diese Sprache gibt es auf dem Handy (noch) nicht. Probiere eine andere oder schalte „offline“ aus.");
                return;
            default:
                if (++errorsInRow < 4) { again(400, true); return; }
        }
        running = false;
        finish();
        a.error("Spracherkennung hat aufgehört", "Fehlercode " + code + ". Tippe nochmal aufs Mikrofon.");
    }
}
