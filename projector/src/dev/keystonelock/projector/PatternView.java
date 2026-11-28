package dev.keystonelock.projector;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Typeface;
import android.view.View;

/** Draws the calibration pattern and two lines of status text. */
final class PatternView extends View {
    /** QR surround. Mid grey reads fine and throws far less light at the wall than white. */
    private final Paint card = new Paint();
    private final Paint black = new Paint();
    private final Paint dot = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint title = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint body = new Paint(Paint.ANTI_ALIAS_FLAG);

    private MarkerLayout layout;
    private String headline = "";
    private String detail = "";

    PatternView(Context context) {
        super(context);
        card.setColor(Color.rgb(150, 150, 150));
        black.setColor(Color.BLACK);
        dot.setColor(Color.rgb(215, 215, 215));
        title.setColor(Color.WHITE);
        title.setTypeface(Typeface.create(Typeface.DEFAULT, Typeface.BOLD));
        body.setColor(Color.rgb(190, 194, 200));
        setBackgroundColor(Color.BLACK);
    }

    void setLayout(MarkerLayout layout) {
        this.layout = layout;
        invalidate();
    }

    void setStatus(String headline, String detail) {
        this.headline = headline;
        this.detail = detail;
        invalidate();
    }

    @Override
    protected void onDraw(Canvas canvas) {
        if (layout == null) {
            return;
        }
        for (MarkerLayout.Marker marker : layout.markers) {
            int quiet = marker.quietZone();
            canvas.drawRect(marker.x - quiet, marker.y - quiet,
                    marker.x + marker.size + quiet, marker.y + marker.size + quiet, card);
            for (int row = 0; row < marker.code.size; row++) {
                for (int column = 0; column < marker.code.size; column++) {
                    if (marker.code.getModule(column, row)) {
                        int left = marker.x + column * marker.module;
                        int top = marker.y + row * marker.module;
                        canvas.drawRect(left, top, left + marker.module, top + marker.module, black);
                    }
                }
            }
        }

        for (int[] centre : layout.dots) {
            canvas.drawCircle(centre[0], centre[1], layout.dotRadius, dot);
        }

        // The text has its own box beside the top-left code, kept clear of dots.
        float left = layout.textBox[0];
        float right = layout.textBox[2];
        title.setTextSize(getHeight() * 0.032f);
        body.setTextSize(getHeight() * 0.023f);
        float y = layout.textBox[1] + getHeight() * 0.01f + title.getTextSize();
        canvas.drawText(headline, left, y, title);
        y += body.getTextSize() * 0.6f;
        for (String line : wrap(detail, body, right - left)) {
            y += body.getTextSize() * 1.35f;
            canvas.drawText(line, left, y, body);
        }
    }

    private static java.util.List<String> wrap(String text, Paint paint, float maxWidth) {
        java.util.List<String> lines = new java.util.ArrayList<>();
        StringBuilder line = new StringBuilder();
        for (String word : text.split(" ")) {
            String candidate = line.length() == 0 ? word : line + " " + word;
            if (paint.measureText(candidate) > maxWidth && line.length() > 0) {
                lines.add(line.toString());
                line = new StringBuilder(word);
            } else {
                line = new StringBuilder(candidate);
            }
        }
        if (line.length() > 0) {
            lines.add(line.toString());
        }
        return lines;
    }
}
