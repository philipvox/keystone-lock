package dev.keystonelock.projector;

import java.io.IOException;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Reads and sets the four keystone corners on an XGIMI projector.
 *
 * XGIMI's own corner API goes through a native service that ordinary apps
 * cannot call. So this drives the firmware's "Precise Correction" window the
 * way a person would, with arrow presses, and reads the result from the lines
 * that window writes to the system log.
 *
 * Measured on a Horizon Pro (XK03H), firmware RT.3.22.314:
 *   - corners live in a 3840 x 2160 space, origin top-left
 *   - one press moves a corner 6 sideways or 3 vertically
 *   - OK selects the next corner: top-left, top-right, bottom-right, bottom-left
 *   - Menu resets everything, so it is never sent
 *   - every press is saved at once, and Back closes the window
 */
final class XgimiKeystone {
    static final int PANEL_WIDTH = 3840;
    static final int PANEL_HEIGHT = 2160;
    static final int STEP_X = 6;
    static final int STEP_Y = 3;

    private static final String OPEN_WINDOW =
            "am startservice -a com.xgimi.misckey.SHOW -p com.xgimi.misckey --ei type 22250 --es param none";
    private static final String WINDOW_NAME = "trapezoidAdj";

    private static final int KEY_BACK = 4;
    private static final int KEY_UP = 19;
    private static final int KEY_DOWN = 20;
    private static final int KEY_LEFT = 21;
    private static final int KEY_RIGHT = 22;
    private static final int KEY_OK = 23;

    /** Most steps one corner takes before moving on, so the shape never passes through a wild state. */
    private static final int STEPS_PER_TURN = 20;

    private static final String LOG_TAG = "KeystoneLock";
    private static final Pattern CORNER_LINE =
            Pattern.compile("#getCorrectKeystone\\] ([0-3])x=(-?\\d+);[0-3]y=(-?\\d+)");

    /** Progress in whole percent while corners are being moved. */
    interface Progress {
        void onProgress(int percent);
    }

    private final AdbClient adb;
    /** True while the firmware's window has been left open between moves. */
    private boolean held;

    XgimiKeystone(AdbClient adb) {
        this.adb = adb;
    }

    /** Corners as {x, y} pairs in firmware order: top-left, top-right, bottom-right, bottom-left. */
    int[][] read() throws IOException {
        String mark = mark();
        openWindow();
        try {
            return latestCorners(mark);
        } finally {
            closeWindow();
        }
    }

    /**
     * Moves the corners to `target` and returns where they ended up. The two
     * differ when the firmware refuses a step that would break its own limits.
     *
     * With `hold`, the firmware's window is left open afterwards, so the next
     * move skips the second or two it takes to open and close. The caller must
     * call release() when the moves are over.
     */
    int[][] apply(int[][] target, Progress progress, boolean hold) throws IOException {
        for (int[] corner : target) {
            if (corner[0] < 0 || corner[0] > PANEL_WIDTH || corner[1] < 0 || corner[1] > PANEL_HEIGHT) {
                throw new IllegalArgumentException("corner outside the panel: " + corner[0] + "," + corner[1]);
            }
        }
        boolean reused = held && windowIsOpen();
        int[][] reached = applyOnce(target, progress, hold, reused);
        if (reused && !same(reached, target)) {
            // A window left open can have had its selected corner changed by a
            // press on the remote, which sends the steps to the wrong corner.
            // Open it afresh, which always starts on the top-left, and go again.
            release();
            reached = applyOnce(target, progress, hold, false);
        }
        return reached;
    }

    /** Closes the window if an earlier move left it open. */
    void release() throws IOException {
        held = false;
        closeWindow();
    }

    boolean isHeld() {
        return held;
    }

    private int[][] applyOnce(int[][] target, Progress progress, boolean hold, boolean reuse) throws IOException {
        boolean finished = false;
        try {
            int[][] current;
            if (reuse) {
                current = latestCorners(null);
            } else {
                held = false;
                String mark = mark();
                openWindow();
                current = latestCorners(mark);
            }
            int[] stepsX = new int[4];
            int[] stepsY = new int[4];
            int total = 0;
            for (int i = 0; i < 4; i++) {
                stepsX[i] = Math.round((target[i][0] - current[i][0]) / (float) STEP_X);
                stepsY[i] = Math.round((target[i][1] - current[i][1]) / (float) STEP_Y);
                total += Math.abs(stepsX[i]) + Math.abs(stepsY[i]);
            }

            int done = 0;
            while (remaining(stepsX, stepsY) > 0) {
                // One full lap of the four corners per command. The window starts
                // on the top-left corner, and four OK presses bring it back there.
                StringBuilder keys = new StringBuilder("input keyevent");
                for (int i = 0; i < 4; i++) {
                    done += take(keys, stepsX, i, KEY_RIGHT, KEY_LEFT);
                    done += take(keys, stepsY, i, KEY_DOWN, KEY_UP);
                    keys.append(' ').append(KEY_OK);
                }
                adb.shell(keys.toString());
                if (progress != null && total > 0) {
                    progress.onProgress(Math.min(99, done * 100 / total));
                }
            }
            if (total > 0) {
                sleep(400);
            }
            // Hundreds of presses can push the mark out of the part of the log
            // that is read back, so take the newest values without it.
            int[][] reached = latestCorners(null);
            finished = true;
            return reached;
        } finally {
            if (hold && finished) {
                held = true;
            } else {
                held = false;
                closeWindow();
            }
        }
    }

    private static boolean same(int[][] a, int[][] b) {
        for (int i = 0; i < 4; i++) {
            if (a[i][0] != b[i][0] || a[i][1] != b[i][1]) {
                return false;
            }
        }
        return true;
    }

    private static int remaining(int[] x, int[] y) {
        int sum = 0;
        for (int i = 0; i < 4; i++) {
            sum += Math.abs(x[i]) + Math.abs(y[i]);
        }
        return sum;
    }

    /** Appends up to STEPS_PER_TURN presses for one axis of one corner. */
    private static int take(StringBuilder keys, int[] steps, int i, int positiveKey, int negativeKey) {
        int count = Math.min(Math.abs(steps[i]), STEPS_PER_TURN);
        int key = steps[i] > 0 ? positiveKey : negativeKey;
        for (int n = 0; n < count; n++) {
            keys.append(' ').append(key);
        }
        steps[i] -= steps[i] > 0 ? count : -count;
        return count;
    }

    // ---- The window ----

    private void openWindow() throws IOException {
        adb.shell(OPEN_WINDOW);
        for (int attempt = 0; attempt < 20; attempt++) {
            sleep(250);
            if (windowIsOpen()) {
                sleep(500);
                return;
            }
        }
        throw new IOException("the projector's keystone window did not open");
    }

    private void closeWindow() throws IOException {
        for (int attempt = 0; attempt < 3 && windowIsOpen(); attempt++) {
            adb.shell("input keyevent " + KEY_BACK);
            sleep(600);
        }
    }

    private boolean windowIsOpen() throws IOException {
        return adb.shell("dumpsys window windows | grep -c 'Window{.*" + WINDOW_NAME + "'").trim().startsWith("1");
    }

    // ---- The log ----

    /** Writes a unique line to the log so later reads can ignore everything before it. */
    private String mark() throws IOException {
        String mark = "mark-" + Long.toHexString(System.nanoTime());
        adb.shell("log -t " + LOG_TAG + " " + mark);
        return mark;
    }

    /**
     * The newest value the firmware logged for each of the four corners. The
     * window logs them when it opens and again after every press. With a mark,
     * only lines after it count, so a stale value from an earlier session can
     * never be mistaken for the current one.
     */
    private int[][] latestCorners(String mark) throws IOException {
        for (int attempt = 0; attempt < 8; attempt++) {
            String log = adb.shell("logcat -d -v brief -t 4000 -s misckey:D " + LOG_TAG + ":I");
            int start = mark == null ? 0 : log.lastIndexOf(mark);
            if (start >= 0) {
                int[][] corners = new int[4][];
                Matcher m = CORNER_LINE.matcher(log.substring(start));
                while (m.find()) {
                    corners[Integer.parseInt(m.group(1))] =
                            new int[] {Integer.parseInt(m.group(2)), Integer.parseInt(m.group(3))};
                }
                if (corners[0] != null && corners[1] != null && corners[2] != null && corners[3] != null) {
                    return corners;
                }
            }
            sleep(300);
        }
        throw new IOException("the projector did not report its keystone corners. "
                + "This firmware may log them differently.");
    }

    private static void sleep(long millis) throws IOException {
        try {
            Thread.sleep(millis);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IOException("interrupted");
        }
    }
}
