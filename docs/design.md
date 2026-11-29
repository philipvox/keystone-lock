# Keystone Lock: design

Date: 2026-11-27. Status: building. Working name, easy to change.

## What it is

A true 16:9 picture on the wall from an XGIMI projector, set once and kept. The projector draws a pattern, an iPhone measures where that pattern lands on the wall in 3D, and the projector's own four-corner keystone is set to the computed result. Nobody measures or touches the wall, and no photo is sent anywhere. Everything runs on the projector and the phone.

## Why

The first user's Horizon Pro sits at an angle to a black wall. XGIMI's auto keystone picks a bad shape there (it throws the picture toward the ceiling and fills the whole lit area), and its manual keystone lets each corner go anywhere with nothing holding the result to 16:9. The owner was squaring the picture by moving the projector.

## Decisions (2026-11-27)

- Calibrate with a LiDAR iPhone (12 Pro or newer Pro).
- XGIMI only. No driver layer for other brands.
- Native iPhone app, source on GitHub. Others build it with their own Apple ID.
- Released as a public GitHub project.

## Not goals

- Other projector brands, Android phones, a web-page calibrator.
- Aspect ratios other than 16:9. The keystone quad carries the 16:9 frame, so any other shape would distort the picture. Wider films are letterboxed by the source, as on any display.
- Focus, zoom, color.

## Prior art

- `tthumbra/hy300-keystone` (2026-09): same idea for the Magcubic HY300. Projector app plus iPhone app with ARKit and LiDAR. No license, so no code is taken from it. It showed that a projector app can reach the projector's own adbd on localhost.
- `Yuvraj675/projector-control` (2026-11, MIT): Android phone app, camera-based keystone for Hisilicon projectors over ADB.
- Epson Setting Assistant: commercial, Epson projectors only.

Credit the first two in the README.

## Facts measured on the Horizon Pro (XK03H, Android TV 11, firmware RT.3.22.314)

| Fact | Value |
|---|---|
| Android framebuffer | 1920 x 1080 |
| Keystone coordinate space | 3840 x 2160, origin top-left |
| Corner order in `getCorrectKeystone` log lines | 0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left |
| One arrow press | x changes by 6, y by 3. Right and Down increase |
| OK in the keystone window | selects the next corner: TL, TR, BR, BL, TL |
| Menu in the keystone window | resets the correction. Never send it |
| Back | closes the window. Values are saved on every press |
| Open the window from the shell | `am startservice -a com.xgimi.misckey.SHOW -p com.xgimi.misckey --ei type 22250 --es param none` |
| Read the corners | opening the window logs four lines, tag `misckey`, `...#getCorrectKeystone] 0x=828;0y=275`. Every applied press logs `GM_DISP_CTRL_KSTADJ ... p_array_x=..., p_array_y=...` (order TL, TR, BL, BR) |
| Probe lines to ignore | after each press the UI calls `setCorrectKeystoneExs` with neighbours of the current value to test limits (`checkTrapezoidCoordinate`). They are not applied |
| adbd | listens on `:::5555`, so an app on the projector can connect to `127.0.0.1:5555` |
| Corners stored on 2026-11-27 before any change | (828,275) (3750,397) (3623,1945) (877,1982). Keep as the restore point |
| Direct corner API | `xgimiKeystone` goes through a native HAL (`xgimi.hardware.gmpf@1.0`). Not callable from an ordinary app, so corners are set with key presses |
| Auto triggers | all off in Keystone Settings and Focus Settings. They must stay off or they overwrite the result |

## Parts

```
keystone-lock/
  projector/   Android app (plain Java, no Gradle)
  ios/         iPhone app (SwiftUI + ARKit)
  ios/Core/    KeystoneCore, a pure Swift package with the geometry. Runs under `swift test` on a Mac
  docs/
```

### Projector app

- Shows the calibration pattern: QR codes at known framebuffer positions on a black ground. The centre code carries the projector's address and a session token. The others carry only their index, so they stay at QR version 1 with large modules.
- Runs a small HTTP server on the LAN while its screen is open. Every request needs the session token from the centre code.
- Talks to the projector's own adbd on `127.0.0.1:5555` with its own RSA key. First use shows Android's "Allow USB debugging?" prompt once. Through that shell it opens the keystone window, sends key presses, and reads `logcat` for the corner values.
- Remembers the corners it found the first time, as the restore point.

HTTP API (JSON):

| Call | Does |
|---|---|
| `GET /state` | framebuffer size, panel size, step sizes, current corners, marker layout |
| `POST /corners` | body: four target corners in panel coordinates. Moves each corner by key presses, reads back, returns the corners actually reached |
| `POST /restore` | puts back the corners saved before the first change |
| `POST /release` | (api 3) closes the firmware's keystone window if a held move left it open, so the pattern shows again |

### iPhone app

1. ARKit world tracking, gravity aligned, vertical plane detection, LiDAR scene depth.
2. Vision reads the QR codes in each camera frame. Each code gives four image corners and its index.
3. Depth samples across the pattern are fitted to a plane (the wall). Each code corner's camera ray is intersected with that plane, which gives its 3D position. Several frames are accumulated and averaged.
4. KeystoneCore turns that into four target corners. The app shows the outline it is about to apply.
5. It posts the corners, the projector applies them, and the app measures again to report the remaining error. One refinement pass if the error is above a threshold.

### KeystoneCore (the math)

Wall coordinates: normal `n` from the fitted plane, up from gravity projected into the plane, right = forward x up. Units are metres but only shape matters.

- `H_fw`: homography from framebuffer pixels to wall coordinates, least squares over all code corners.
- `K`: the current keystone warp, framebuffer rectangle to the four stored panel corners.
- `H_pw = H_fw * K^-1`: panel to wall, the projector's raw throw. Independent of the current correction.
- Lit area: `H_pw` applied to the full 3840 x 2160 panel.
- Target (default, `Fit.keepCurrent`): a level 16:9 rectangle at the current picture's centre, with width `(meanWidth + meanHeight * 16/9) / 2`, shrunk about its centre if it reaches past the lit area. The owner, 2026-11-27, after the first run on the wall made the picture far too big: "it should fix what you already have to be the right aspect ratio".
- Target (`Fit.largest`, kept in the core but not offered in the app): the largest level 16:9 rectangle inside the lit area, a 3-variable linear program with 16 constraints solved by enumerating vertices.
- New corners: `H_pw^-1` of the target's corners, rounded to the step grid (6, 3).
- Check after applying: measure again, and report level error (degrees), aspect error (percent) and corner right-angle error.

## Safety

- The restore point is saved before the first key press and never overwritten.
- `Menu` is never sent. Corners are range-checked to the panel before any press.
- After applying, the corners are read back from the log. A mismatch is reported to the phone.
- The HTTP server only listens while the calibration screen is open, and needs the token that is only visible on the wall.

## State on 2026-11-27

Verified on the Horizon Pro:

- The projector app's ADB client authenticates to `127.0.0.1:5555` with its own key. The approval prompt appeared once and not again after a reinstall.
- All nine QR codes of the pattern decode with Apple's Vision framework from a screenshot, corners within about 3 pixels of where they were drawn.
- `GET /state` returns the corners the firmware has stored. A request without the token gets 401.
- `POST /corners` moved four corners by 2, 1, 1 and 2 steps in 5.4 seconds and the read-back matched exactly. `POST /restore` put them back exactly.
- A corner outside the panel is refused with a plain message and nothing moves.
- The HTTP port closes when the app's screen is left.

Verified on the Mac: 23 tests in `ios/Core`, including a simulated angled projector, corner matching with rotated detections, and placing corners on a wall from moving camera frames.

First run on the wall, 2026-11-27, iPhone 17 Pro: the app found the pattern, connected, measured, applied and checked without errors. The owner's verdict was that it works but made the picture far too big, which led to `Fit.keepCurrent`. The measured numbers from that run were not recorded.

Still to confirm on the wall: that the result looks level and 16:9 to the eye. The order to check is: QR codes read at viewing distance, depth points returned on the black wall, the wall's fitted angle, then the size and direction of the proposed corner moves before applying anything.

Not done: large moves (hundreds of steps) through the firmware window, the firmware's refusal behavior at its limits, a progress display on the phone while corners move (added in the fourth round).

## Second round, 2026-11-27: dots replace code corners

The owner after the `Fit.keepCurrent` build: "much better still not perfect, corners don't look right and it took a few tries". They suspected the glow of the white QR cards. Three causes were addressed together:

- **Glow.** Nine white cards lit about a third of the picture. The pattern is now five grey codes (corners and centre) and about 95 light-grey dots on black: 12% of the light of an all-white picture.
- **Imprecise corners.** Vision placed some QR corners 3 to 4 pixels off even on a clean screenshot, always the same corners, so averaging frames did not help. The codes now only give the rough layout. The measured points are the dots, each located by its brightness-weighted centre (`DotFinder`), which a test shows holds within 0.15 pixel under threefold overexposure.
- **No self-check.** The app now shows how many points it used and how closely they agree with one flat projection (`Solver.spread`, in millimetres), and after applying it refines automatically, up to twice, if the measured result is off by more than 0.12 degrees of tilt, 0.15 degrees at a corner or 0.3% of shape.

Also: the camera's exposure is biased two stops darker, and dots keep three radii clear of codes and text so nothing else bright falls in a dot's search window.

`GET /state` gained `dots` and `dotRadius` and reports `api: 2`.

If the result is still off after this, the agreement figure says where to look. A few millimetres or more with many points means the projector's four-corner correction is not a plain projective warp, or the wall is not flat, and the model in `Solver` has to change. Under a millimetre with a visibly wrong picture means the wall plane or gravity is off, which is ARKit and LiDAR.

## Third round, 2026-11-27: the picture is placed by hand, the shape stays locked

The owner: "the image may be perfectly calibrated but my walls and the projector screen may not be". Level to gravity is the wrong target when the screen hangs a little off, so the picture is now placed by hand:

- `Placement` (centre, width, tilt) describes the picture. `Solver.place` turns any placement into keystone corners from the stored panel-to-wall map, with no new measurement. It refuses a placement that leaves the lit area.
- The phone has Tilt, Size and Move controls after a calibration. Steps are 0.1 degree, 1% of width and 0.5% of width. Taps are gathered for 0.9 seconds and sent as one move, since each move costs the projector a few seconds.
- The chosen tilt is saved on the phone (`UserDefaults`, key `tiltDegrees`) and used by every later Measure, so a calibration returns to the screen's angle. "Level" sets it back to zero.
- `Quality` is judged against the wanted tilt, and reports the picture's actual tilt separately.
- "Check" measures without moving anything. "Measure again" recalibrates.
- The panel also shows the wall's lean and a `ThrowReport`: how much taller one side of the uncorrected picture is, how much wider the top or bottom is, and its tilt. Angles for the projector's aim were left out because they depend on the lens's throw ratio and vertical offset, which are not measured.

Untested on the wall as of this note.

## Fourth round, 2026-11-28: icon, quicker hand adjustments, loose ends

Built without the projector on the network. The iPhone app is installed; the projector app (0.2, `api: 3`) is built but not installed, and nothing in this round has run against the projector yet.

- **Icon.** `art/icon.svg` and `art/banner.svg` are the sources: a faint skewed beam (the raw throw) around a glowing white 16:9 rectangle, with orange brackets locking its corners, on a near-black gradient. Rendered with `rsvg-convert` into the iPhone asset catalog (one 1024 px image, no alpha) and the projector app's `res/` (192 px launcher icon, 320 x 180 TV banner). `projector/build.sh` now compiles `res/` with `aapt2 compile`.
- **Held keystone window.** `POST /corners` takes `"hold": true`. The firmware's window then stays open after the move, and the next move skips opening and closing it, which was most of the cost of a one-step nudge. It closes after 6 seconds with no move, on `POST /release`, on any move without `hold`, and when the app is left. A held window can have its selected corner changed by the remote, which would send steps to the wrong corner, so a held move that does not land exactly is redone once from a freshly opened window.
- **iPhone, hand controls.** They stay on screen while a move is in flight, and taps made meanwhile go out in the next move. Buttons repeat while held (iOS 17 and later). The tilt is shown as a number. Taps wait 0.35 s (was 0.9 s) when the projector app supports `hold`. Check and Measure again send `/release` first.
- **iPhone, the rest.** A long move shows how far along it is (polls `GET /state` for `progress`). The app reconnects by itself when the pattern carries a new token, which happens every time the projector app is reopened. The phone stays awake while the app is open. Haptics on done, failure and out of reach. Plain messages for camera access refused and for the local network being blocked.
- **Old and new together.** A new phone app with the old projector app (`api: 2`) behaves as before: `hold` is ignored and never asked for.

To finish when the projector is on: `cd projector && ./build.sh install <projector-ip>`, then time a held one-step move and confirm the window closes after 6 seconds and on leaving the app.

## Open questions

- LiDAR on a black wall at 3 to 4 metres. Black paint can absorb the infrared. If depth is too sparse, fall back to ARKit's detected vertical plane.
- XGIMI's limits on how far a corner may move (`checkTrapezoidCoordinate`). A refused press shows up in the read-back.
- Whether Image zoom and Screen Shift act before or after the keystone warp. The measure-again step covers it either way.
- Other XGIMI models and firmware may log differently. The README must say which model and firmware it was built on.
