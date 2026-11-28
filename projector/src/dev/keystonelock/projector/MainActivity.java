package dev.keystonelock.projector;

import android.app.Activity;
import android.content.SharedPreferences;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import android.view.View;
import android.view.WindowManager;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.security.SecureRandom;
import java.util.Collections;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * The calibration screen. While it is open it shows the pattern, answers the
 * phone over HTTP, and moves the keystone corners when asked.
 */
public class MainActivity extends Activity implements HttpServer.Handler {
    private static final String TAG = "KeystoneLock";
    private static final int PORT = 8765;
    private static final String PREFS = "keystone-lock";
    private static final String KEY_RESTORE = "restore_corners";

    private final Handler main = new Handler(Looper.getMainLooper());
    /** Everything that talks to adbd runs here, one job at a time. */
    private ExecutorService worker;

    private PatternView view;
    private MarkerLayout layout;
    private HttpServer server;
    private AdbClient adb;
    private XgimiKeystone keystone;
    private String token;

    private volatile String status = "starting";
    private volatile String message = "";
    private volatile int[][] corners;
    private volatile int[][] restorePoint;
    private volatile int progress = -1;
    private volatile boolean holding;

    /** How long the firmware's keystone window may stay open with no move asked for. */
    private static final long HOLD_MS = 6_000;
    private final Runnable endHold = new Runnable() {
        @Override
        public void run() {
            final ExecutorService jobs = worker;
            if (jobs == null || jobs.isShutdown()) {
                return;
            }
            jobs.execute(new Runnable() {
                @Override
                public void run() {
                    releaseWindow();
                }
            });
        }
    };

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        view = new PatternView(this);
        setContentView(view);
        view.setSystemUiVisibility(View.SYSTEM_UI_FLAG_FULLSCREEN
                | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                | View.SYSTEM_UI_FLAG_LAYOUT_STABLE);

        byte[] random = new byte[4];
        new SecureRandom().nextBytes(random);
        StringBuilder hex = new StringBuilder();
        for (byte b : random) {
            hex.append(String.format("%02x", b));
        }
        token = hex.toString();
        restorePoint = parseCorners(getPreferences().getString(KEY_RESTORE, null));

        view.addOnLayoutChangeListener(new View.OnLayoutChangeListener() {
            @Override
            public void onLayoutChange(View v, int l, int t, int r, int b, int ol, int ot, int or, int ob) {
                int width = r - l;
                int height = b - t;
                if (width > 0 && height > 0 && (layout == null || layout.width != width || layout.height != height)) {
                    layout = new MarkerLayout(width, height, localAddress() + ":" + PORT + "|" + token);
                    view.setLayout(layout);
                }
            }
        });
    }

    @Override
    protected void onStart() {
        super.onStart();
        worker = Executors.newSingleThreadExecutor();
        server = new HttpServer(PORT, token, this);
        try {
            server.start();
        } catch (Exception e) {
            setStatus("error", "Could not start listening on port " + PORT + ": " + e.getMessage());
            return;
        }
        setStatus("connecting", "Connecting to the projector's debugging service.");
        worker.execute(new Runnable() {
            @Override
            public void run() {
                connectAndRead();
            }
        });
    }

    @Override
    protected void onStop() {
        if (server != null) {
            server.stop();
        }
        main.removeCallbacks(endHold);
        if (worker != null) {
            // Never leave the firmware's keystone window open behind us.
            if (holding) {
                worker.execute(new Runnable() {
                    @Override
                    public void run() {
                        releaseWindow();
                    }
                });
                worker.shutdown();
                try {
                    worker.awaitTermination(3, java.util.concurrent.TimeUnit.SECONDS);
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                }
            }
            worker.shutdownNow();
        }
        if (adb != null) {
            adb.close();
        }
        super.onStop();
    }

    private void connectAndRead() {
        try {
            adb = new AdbClient(getFilesDir());
            adb.connect("127.0.0.1", 5555, new AdbClient.PromptListener() {
                @Override
                public void onWaitingForApproval() {
                    setStatus("waiting_for_approval",
                            "The projector is asking to allow USB debugging. "
                            + "Tick Always allow, then choose Allow.");
                }
            });
            keystone = new XgimiKeystone(adb);
            setStatus("connecting", "Reading the current keystone.");
            corners = keystone.read();
            if (restorePoint == null) {
                restorePoint = corners;
                getPreferences().edit().putString(KEY_RESTORE, formatCorners(corners)).apply();
            }
            setStatus("ready", "Open Keystone Lock on your iPhone and point it at this pattern.");
        } catch (java.net.ConnectException e) {
            setStatus("error", "Network debugging is off. Turn on USB debugging in "
                    + "Settings, Device Preferences, Developer options.");
        } catch (Exception e) {
            Log.e(TAG, "setup failed", e);
            setStatus("error", String.valueOf(e.getMessage()));
        }
    }

    // ---- HTTP ----

    @Override
    public HttpServer.Response handle(String method, String path, String body) {
        try {
            if (method.equals("GET") && path.equals("/state")) {
                return new HttpServer.Response(200, state().toString());
            }
            if (method.equals("POST") && path.equals("/corners")) {
                JSONObject asked = new JSONObject(body);
                JSONArray wanted = asked.getJSONArray("corners");
                final int[][] target = new int[4][2];
                for (int i = 0; i < 4; i++) {
                    target[i][0] = wanted.getJSONArray(i).getInt(0);
                    target[i][1] = wanted.getJSONArray(i).getInt(1);
                }
                return move(target, asked.optBoolean("hold", false));
            }
            if (method.equals("POST") && path.equals("/restore")) {
                if (restorePoint == null) {
                    return new HttpServer.Response(409, HttpServer.error("nothing saved to restore"));
                }
                return move(restorePoint, false);
            }
            if (method.equals("POST") && path.equals("/release")) {
                // Closes the keystone window so the pattern shows again.
                main.removeCallbacks(endHold);
                worker.submit(new Runnable() {
                    @Override
                    public void run() {
                        releaseWindow();
                    }
                }).get();
                return new HttpServer.Response(200, state().toString());
            }
            return new HttpServer.Response(404, HttpServer.error("no such call"));
        } catch (JSONException | IllegalArgumentException e) {
            return new HttpServer.Response(400, HttpServer.error(String.valueOf(e.getMessage())));
        } catch (Exception e) {
            Log.e(TAG, "request failed", e);
            return new HttpServer.Response(500, HttpServer.error(String.valueOf(e.getMessage())));
        }
    }

    /** Runs on the worker. */
    private void releaseWindow() {
        try {
            if (keystone != null && keystone.isHeld()) {
                keystone.release();
            }
        } catch (Exception e) {
            Log.w(TAG, "could not close the keystone window", e);
        } finally {
            holding = false;
        }
    }

    private HttpServer.Response move(final int[][] target, final boolean hold) throws Exception {
        if (keystone == null || !status.equals("ready")) {
            return new HttpServer.Response(409, HttpServer.error("not ready: " + message));
        }
        for (int[] corner : target) {
            if (corner[0] < 0 || corner[0] > XgimiKeystone.PANEL_WIDTH
                    || corner[1] < 0 || corner[1] > XgimiKeystone.PANEL_HEIGHT) {
                return new HttpServer.Response(400, HttpServer.error(
                        "corner " + corner[0] + "," + corner[1] + " is outside the "
                        + XgimiKeystone.PANEL_WIDTH + " x " + XgimiKeystone.PANEL_HEIGHT + " panel"));
            }
        }
        main.removeCallbacks(endHold);
        int[][] reached = worker.submit(new Callable<int[][]>() {
            @Override
            public int[][] call() throws Exception {
                setStatus("applying", "Moving the corners.");
                try {
                    int[][] result = keystone.apply(target, new XgimiKeystone.Progress() {
                        @Override
                        public void onProgress(int percent) {
                            progress = percent;
                        }
                    }, hold);
                    corners = result;
                    return result;
                } finally {
                    progress = -1;
                    holding = keystone.isHeld();
                    if (holding) {
                        main.postDelayed(endHold, HOLD_MS);
                    }
                    setStatus("ready", "Open Keystone Lock on your iPhone and point it at this pattern.");
                }
            }
        }).get();

        JSONObject reply = state();
        reply.put("requested", toJson(target));
        reply.put("exact", sameCorners(target, reached));
        return new HttpServer.Response(200, reply.toString());
    }

    private JSONObject state() throws JSONException {
        JSONObject json = new JSONObject();
        json.put("app", "keystone-lock");
        json.put("api", 3);
        json.put("model", Build.MODEL);
        json.put("firmware", Build.DISPLAY);
        json.put("status", status);
        json.put("message", message);
        json.put("progress", progress);
        json.put("holding", holding);
        json.put("panel", new JSONArray().put(XgimiKeystone.PANEL_WIDTH).put(XgimiKeystone.PANEL_HEIGHT));
        json.put("step", new JSONArray().put(XgimiKeystone.STEP_X).put(XgimiKeystone.STEP_Y));
        json.put("corners", corners == null ? JSONObject.NULL : toJson(corners));
        json.put("restore", restorePoint == null ? JSONObject.NULL : toJson(restorePoint));
        MarkerLayout current = layout;
        if (current != null) {
            json.put("framebuffer", new JSONArray().put(current.width).put(current.height));
            JSONArray markers = new JSONArray();
            for (MarkerLayout.Marker marker : current.markers) {
                markers.put(new JSONObject().put("id", marker.id).put("corners", toJson(marker.corners())));
            }
            json.put("markers", markers);
            JSONArray dots = new JSONArray();
            for (int[] dot : current.dots) {
                dots.put(new JSONArray().put(dot[0]).put(dot[1]));
            }
            json.put("dots", dots);
            json.put("dotRadius", current.dotRadius);
        }
        return json;
    }

    // ---- Helpers ----

    private void setStatus(final String newStatus, final String newMessage) {
        status = newStatus;
        message = newMessage;
        main.post(new Runnable() {
            @Override
            public void run() {
                view.setStatus("Keystone Lock", newMessage);
            }
        });
    }

    private SharedPreferences getPreferences() {
        return getSharedPreferences(PREFS, MODE_PRIVATE);
    }

    private static JSONArray toJson(int[][] points) {
        JSONArray array = new JSONArray();
        for (int[] p : points) {
            array.put(new JSONArray().put(p[0]).put(p[1]));
        }
        return array;
    }

    private static boolean sameCorners(int[][] a, int[][] b) {
        for (int i = 0; i < 4; i++) {
            if (a[i][0] != b[i][0] || a[i][1] != b[i][1]) {
                return false;
            }
        }
        return true;
    }

    private static String formatCorners(int[][] c) {
        StringBuilder s = new StringBuilder();
        for (int i = 0; i < 4; i++) {
            s.append(i == 0 ? "" : ";").append(c[i][0]).append(',').append(c[i][1]);
        }
        return s.toString();
    }

    private static int[][] parseCorners(String text) {
        if (text == null) {
            return null;
        }
        try {
            String[] parts = text.split(";");
            int[][] c = new int[4][2];
            for (int i = 0; i < 4; i++) {
                String[] xy = parts[i].split(",");
                c[i][0] = Integer.parseInt(xy[0]);
                c[i][1] = Integer.parseInt(xy[1]);
            }
            return c;
        } catch (RuntimeException e) {
            return null;
        }
    }

    /** This projector's address on the home network. */
    private static String localAddress() {
        try {
            for (NetworkInterface network : Collections.list(NetworkInterface.getNetworkInterfaces())) {
                if (!network.isUp() || network.isLoopback()) {
                    continue;
                }
                for (InetAddress address : Collections.list(network.getInetAddresses())) {
                    if (address instanceof Inet4Address && address.isSiteLocalAddress()) {
                        return address.getHostAddress();
                    }
                }
            }
        } catch (Exception e) {
            Log.w(TAG, "could not find the local address", e);
        }
        return "0.0.0.0";
    }
}
