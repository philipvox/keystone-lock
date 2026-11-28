package dev.keystonelock.projector;

import io.nayuki.qrcodegen.QrCode;
import io.nayuki.qrcodegen.QrSegment;

import java.util.ArrayList;
import java.util.List;

/**
 * Where the calibration pattern sits on the screen.
 *
 * Two kinds of mark, with two jobs:
 *
 *   - Five QR codes, one near each corner and one in the middle. The phone
 *     reads them to learn which way up the picture is and roughly where
 *     everything is. The middle one also carries the address and token the
 *     phone needs to talk to this app.
 *   - A grid of dots. These are what is actually measured. The phone finds
 *     each dot's centre of brightness, which stays put when the dot blooms or
 *     blurs in the camera. An edge does not.
 *
 * The pattern is mostly black on purpose. Less light on the wall means less
 * glare in the camera.
 */
final class MarkerLayout {
    /** Squares along one side of a QR code: version 1 is 21, version 3 is 29. */
    private static final int OUTER_VERSION = 1;
    private static final int CENTRE_VERSION = 3;
    /** Blank squares a QR code needs around it to be read. */
    private static final int QUIET_ZONE = 4;
    static final int CENTRE_ID = 4;

    private static final int DOT_COLUMNS = 15;
    private static final int DOT_ROWS = 9;

    static final class Marker {
        final int id;
        final QrCode code;
        /** Top-left of the code itself, not of its surround. */
        final int x;
        final int y;
        final int size;
        final int module;

        Marker(int id, QrCode code, int x, int y, int module) {
            this.id = id;
            this.code = code;
            this.x = x;
            this.y = y;
            this.module = module;
            this.size = code.size * module;
        }

        int quietZone() {
            return QUIET_ZONE * module;
        }

        /** Clockwise from top-left, in screen pixels. */
        int[][] corners() {
            return new int[][] {{x, y}, {x + size, y}, {x + size, y + size}, {x, y + size}};
        }
    }

    final int width;
    final int height;
    final List<Marker> markers = new ArrayList<>();
    /** Dot centres in screen pixels. */
    final List<int[]> dots = new ArrayList<>();
    final int dotRadius;
    /** Where the status text goes: left, top, right, bottom. No dot is drawn here. */
    final int[] textBox;

    /**
     * @param centrePayload text after the marker number in the middle code,
     *                      such as "192.168.1.20:8765|a1b2c3d4"
     */
    MarkerLayout(int width, int height, String centrePayload) {
        this.width = width;
        this.height = height;

        // 10 pixels per square at 1920 wide, and in proportion at other sizes.
        int module = Math.max(4, Math.round(width * 10f / 1920f));
        int margin = Math.round(width * 40f / 1920f);
        dotRadius = Math.max(6, Math.round(width * 14f / 1920f));

        for (int row = 0; row < 3; row++) {
            for (int column = 0; column < 3; column++) {
                // Corners and centre only.
                if ((row == 1) != (column == 1)) {
                    continue;
                }
                int id = row * 3 + column;
                boolean centre = id == CENTRE_ID;
                String text = "KL" + id + (centre ? "|" + centrePayload : "");
                int version = centre ? CENTRE_VERSION : OUTER_VERSION;
                QrCode code = QrCode.encodeSegments(
                        QrSegment.makeSegments(text), QrCode.Ecc.MEDIUM, version, version, -1, true);

                int size = code.size * module;
                int card = size + 2 * QUIET_ZONE * module;
                int cardX = place(column, width, card, margin);
                int cardY = place(row, height, card, margin);
                markers.add(new Marker(id, code, cardX + QUIET_ZONE * module, cardY + QUIET_ZONE * module, module));
            }
        }

        Marker first = markers.get(0);
        int textLeft = first.x + first.size + first.quietZone() + Math.round(width * 0.02f);
        textBox = new int[] {
            textLeft, first.y - Math.round(height * 0.01f),
            textLeft + Math.round(width * 0.24f), first.y + Math.round(height * 0.17f)
        };

        // Dots reach almost to the picture's edge, because the picture's own
        // corners are what has to end up right.
        int inset = dotRadius * 2 + 2;
        // The phone looks for each dot in a window about 2.5 dot radii to each side.
        // Nothing else bright may fall inside it.
        int clearance = dotRadius * 3 + 4;
        for (int row = 0; row < DOT_ROWS; row++) {
            for (int column = 0; column < DOT_COLUMNS; column++) {
                int x = inset + Math.round(column * (width - 2f * inset) / (DOT_COLUMNS - 1));
                int y = inset + Math.round(row * (height - 2f * inset) / (DOT_ROWS - 1));
                if (!isTaken(x, y, clearance)) {
                    dots.add(new int[] {x, y});
                }
            }
        }
    }

    private boolean isTaken(int x, int y, int clearance) {
        for (Marker m : markers) {
            int q = m.quietZone() + clearance;
            if (x >= m.x - q && x <= m.x + m.size + q && y >= m.y - q && y <= m.y + m.size + q) {
                return true;
            }
        }
        return x >= textBox[0] - clearance && x <= textBox[2] + clearance
                && y >= textBox[1] - clearance && y <= textBox[3] + clearance;
    }

    /** Left or top edge of a card in slot 0, 1 or 2 along one axis. */
    private static int place(int slot, int extent, int card, int margin) {
        if (slot == 0) {
            return margin;
        }
        if (slot == 1) {
            return (extent - card) / 2;
        }
        return extent - margin - card;
    }
}
