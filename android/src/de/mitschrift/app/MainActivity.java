package de.mitschrift.app;

import android.Manifest;
import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Parcelable;
import android.provider.OpenableColumns;
import android.speech.SpeechRecognizer;
import android.view.Window;
import android.view.WindowManager;
import android.webkit.JavascriptInterface;
import android.webkit.WebChromeClient;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Toast;

import org.json.JSONObject;

import java.io.OutputStream;
import java.nio.charset.StandardCharsets;

/**
 * Mitschrift – Sprache und Audiodateien in Text umwandeln.
 * Die Oberfläche ist dieselbe HTML-Seite wie in der Mac-App (assets/index.html).
 */
public class MainActivity extends Activity {
    static final int REQ_MIC = 1;
    static final int REQ_PICK = 2;
    static final int REQ_SAVE = 3;

    WebView web;
    LiveDictation live;
    FileTranscriber files;

    boolean pageReady = false;
    String lang = "de-DE";
    boolean offline = true;
    Uri pendingUri;          // über "Teilen" hereingekommen, wartet auf die Oberfläche
    boolean pendingLive = false;
    String pendingSaveText;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        Window w = getWindow();
        w.setStatusBarColor(0xFF5E1A2B);
        w.setNavigationBarColor(0xFF4A1220);

        live = new LiveDictation(this);
        files = new FileTranscriber(this);

        web = new WebView(this);
        web.setBackgroundColor(0xFFF6EFEC);
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        web.addJavascriptInterface(new Bridge(), "AndroidBridge");
        web.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, String url) {
                if (url.startsWith("file:///android_asset/")) return false;
                try { startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url))); } catch (Exception ignored) { }
                return true;
            }
        });
        web.setWebChromeClient(new WebChromeClient());
        setContentView(web);
        web.loadUrl("file:///android_asset/index.html");
        takeIntent(getIntent());
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        takeIntent(intent);
    }

    @Override
    protected void onStop() {
        super.onStop();
        // Ohne Vordergrund-Dienst darf das Mikrofon im Hintergrund nicht weiterlaufen
        if (live.isRunning()) live.stop();
    }

    @Override
    protected void onDestroy() {
        live.destroy();
        files.cancel();
        super.onDestroy();
    }

    // ------------------------------------------------------------ Brücke zur Oberfläche
    public class Bridge {
        @JavascriptInterface
        public void post(final String json) {
            runOnUiThread(new Runnable() { public void run() { handle(json); } });
        }
    }

    void handle(String json) {
        try {
            JSONObject o = new JSONObject(json);
            String cmd = o.optString("cmd");
            if (o.has("lang")) lang = o.optString("lang", lang);
            if (o.has("offline")) offline = o.optBoolean("offline", offline);
            switch (cmd) {
                case "ready":
                    pageReady = true;
                    sendInfo();
                    if (pendingUri != null) { Uri u = pendingUri; pendingUri = null; startFile(u); }
                    break;
                case "live.start": startLive(); break;
                case "live.stop": live.stop(); break;
                case "file.pick": pickFile(); break;
                case "file.cancel": files.cancel(); break;
                case "copy": copy(o.optString("text")); break;
                case "share": share(o.optString("text")); break;
                case "save": save(o.optString("text"), o.optString("name", "Mitschrift.txt")); break;
            }
        } catch (Exception e) {
            error("Fehler", e.getMessage());
        }
    }

    void emit(final JSONObject o) {
        runOnUiThread(new Runnable() {
            public void run() {
                if (web != null) web.evaluateJavascript("window.onNative&&window.onNative(" + o.toString() + ")", null);
            }
        });
    }

    void emit(String type, Object... kv) {
        try {
            JSONObject o = new JSONObject();
            o.put("type", type);
            for (int i = 0; i + 1 < kv.length; i += 2) o.put((String) kv[i], kv[i + 1]);
            emit(o);
        } catch (Exception ignored) { }
    }

    void error(String title, String msg) { emit("error", "title", title, "msg", msg == null ? "" : msg); }
    void state(String st, String msg, String hint) {
        if (msg == null && hint == null) emit("state", "state", st);
        else emit("state", "state", st, "msg", msg == null ? "" : msg, "hint", hint == null ? "" : hint);
        if ("listening".equals(st)) getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        else getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
    }

    void sendInfo() {
        boolean liveOk = SpeechRecognizer.isRecognitionAvailable(this);
        boolean fileOk = FileTranscriber.supported(this);
        String note = "";
        if (!fileOk) {
            note = Build.VERSION.SDK_INT < 33
                    ? "Audiodateien umwandeln geht erst ab Android 13."
                    : "Für Audiodateien fehlt die Offline-Spracherkennung von Google auf diesem Handy.";
        }
        emit("info", "platform", "android", "live", liveOk, "fileSupport", fileOk, "fileNote", note, "offline", true);
        if (!liveOk) error("Keine Spracherkennung gefunden",
                "Bitte die Google-App bzw. „Speech Services by Google“ aus dem Play Store installieren oder aktualisieren.");
    }

    // ------------------------------------------------------------ Live-Diktat
    void startLive() {
        if (files.isRunning()) return;
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            pendingLive = true;
            requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO}, REQ_MIC);
            return;
        }
        live.start(lang, offline);
    }

    @Override
    public void onRequestPermissionsResult(int code, String[] perms, int[] res) {
        if (code == REQ_MIC && pendingLive) {
            pendingLive = false;
            if (res.length > 0 && res[0] == PackageManager.PERMISSION_GRANTED) live.start(lang, offline);
            else error("Kein Mikrofon-Zugriff", "Erlaube das Mikrofon in den Einstellungen → Apps → Mitschrift → Berechtigungen.");
        }
    }

    // ------------------------------------------------------------ Dateien
    void pickFile() {
        if (live.isRunning() || files.isRunning()) return;
        Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT);
        i.addCategory(Intent.CATEGORY_OPENABLE);
        i.setType("*/*");
        i.putExtra(Intent.EXTRA_MIME_TYPES, new String[]{"audio/*", "application/ogg", "video/mp4"});
        try {
            startActivityForResult(i, REQ_PICK);
        } catch (ActivityNotFoundException e) {
            error("Dateiauswahl fehlt", "Auf diesem Handy gibt es keine App zur Dateiauswahl.");
        }
    }

    void takeIntent(Intent i) {
        if (i == null) return;
        Uri u = null;
        if (Intent.ACTION_SEND.equals(i.getAction())) {
            Parcelable p = i.getParcelableExtra(Intent.EXTRA_STREAM);
            if (p instanceof Uri) u = (Uri) p;
        } else if (Intent.ACTION_VIEW.equals(i.getAction())) {
            u = i.getData();
        }
        if (u == null) return;
        i.setAction(Intent.ACTION_MAIN); // nicht nochmal verarbeiten
        if (pageReady) startFile(u); else pendingUri = u;
    }

    void startFile(Uri u) {
        if (live.isRunning()) live.stop();
        if (files.isRunning()) { emit("toast", "msg", "Es wird gerade schon eine Datei umgewandelt"); return; }
        files.start(u, nameOf(u), lang);
    }

    String nameOf(Uri u) {
        String n = null;
        try (Cursor c = getContentResolver().query(u, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (c != null && c.moveToFirst()) n = c.getString(0);
        } catch (Exception ignored) { }
        if (n == null) n = u.getLastPathSegment();
        return n == null ? "Audiodatei" : n;
    }

    @Override
    protected void onActivityResult(int code, int result, Intent data) {
        super.onActivityResult(code, result, data);
        if (code == REQ_PICK && result == RESULT_OK && data != null && data.getData() != null) {
            startFile(data.getData());
        } else if (code == REQ_SAVE) {
            String text = pendingSaveText;
            pendingSaveText = null;
            if (result == RESULT_OK && data != null && data.getData() != null && text != null) {
                try (OutputStream out = getContentResolver().openOutputStream(data.getData(), "wt")) {
                    out.write(text.getBytes(StandardCharsets.UTF_8));
                    emit("toast", "msg", "Gespeichert");
                } catch (Exception e) {
                    error("Speichern ging nicht", e.getMessage());
                }
            }
        }
    }

    // ------------------------------------------------------------ Kopieren / Teilen / Speichern
    void copy(String text) {
        ClipboardManager cm = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
        cm.setPrimaryClip(ClipData.newPlainText("Mitschrift", text));
        if (Build.VERSION.SDK_INT < 33) emit("toast", "msg", "Kopiert");
    }

    void share(String text) {
        Intent i = new Intent(Intent.ACTION_SEND);
        i.setType("text/plain");
        i.putExtra(Intent.EXTRA_TEXT, text);
        i.putExtra(Intent.EXTRA_SUBJECT, "Mitschrift");
        try { startActivity(Intent.createChooser(i, "Text teilen mit …")); }
        catch (ActivityNotFoundException e) { Toast.makeText(this, "Keine App zum Teilen gefunden", Toast.LENGTH_SHORT).show(); }
    }

    void save(String text, String name) {
        pendingSaveText = text;
        Intent i = new Intent(Intent.ACTION_CREATE_DOCUMENT);
        i.addCategory(Intent.CATEGORY_OPENABLE);
        i.setType("text/plain");
        i.putExtra(Intent.EXTRA_TITLE, name);
        try { startActivityForResult(i, REQ_SAVE); }
        catch (ActivityNotFoundException e) { pendingSaveText = null; error("Speichern ging nicht", "Keine Dateiablage gefunden."); }
    }
}
