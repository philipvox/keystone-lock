<img src="docs/images/icon.png" width="128" alt="Keystone Lock icon: a white 16:9 rectangle with orange corner brackets">

# Keystone Lock

A true 16:9 picture from an XGIMI projector that sits at an angle to the wall, set once and kept.

The projector draws a pattern. An iPhone measures where the pattern lands on the wall in 3D. The projector's own four-corner keystone is then set so the picture stays where you put it, at about the size you had it, but level and exactly 16:9. You do not measure or touch the wall, and no photo is sent anywhere. Everything runs on the projector and the phone, over your home network.

## Status

This is an early version, built and tested on one projector:

| | |
|---|---|
| Projector | XGIMI Horizon Pro (model `XK03H`), Android TV 11, firmware `RT.3.22.314` |
| Phone | an iPhone with LiDAR (12 Pro or a newer Pro) |

What has been checked, and what has not:

- The projector app's corner control was tested on the projector: moves land exactly and the restore point returns exactly.
- The geometry has 34 tests that run on a Mac.
- The whole thing has run end to end on one black wall with an iPhone 17 Pro. It produced a picture that was close but not yet perfect at the corners.
- Version 0.2 (a dot grid for measuring, hand controls, quicker hand adjustments) has not yet been run on a wall. Expect rough edges.

Other XGIMI models may work if their firmware has the same "Precise Correction" keystone screen and logs corners the same way. Other brands will not.

## Why this exists

XGIMI's auto keystone uses a camera beside the lens. From there a skewed picture looks almost square, so the projector has little to go on, and on a dark wall it has less. Its manual keystone lets you drag each corner anywhere, with nothing holding the result to 16:9. A phone a few metres back sees the skew plainly, and with LiDAR it knows the wall's angle and which way is down.

## How it works

![The calibration pattern the projector shows: five grey QR codes and a grid of light dots on black](docs/images/pattern.png)

The pattern the projector shows. The codes tell the phone roughly where everything is. The dots are what it measures.

1. The projector app shows five QR codes and a grid of dots at known screen positions. The middle code carries the projector's address and a one-time token.
2. The iPhone app reads the codes with Vision to learn roughly where everything is, then finds the centre of each dot, which can be located far more exactly than a code's corner. ARKit tracks the room. LiDAR depth points across the pattern are fitted to a plane, which is the wall. Each dot's line of sight is intersected with that plane.
3. From those points the app works out the projector's raw throw and where the picture sits now. It keeps that centre and about that size, makes it a level 16:9 rectangle, and converts the corners to the projector's keystone coordinates.
4. The projector app moves each corner there with the same arrow presses a person would use in XGIMI's "Precise Correction" screen, then reads the result back from the system log.
5. The phone measures again and shows how level and how close to 16:9 the picture now is. If it is short of square it corrects once or twice more.
6. You can then turn, resize and move the picture by hand. It stays 16:9, so it can be matched to a screen or wall that is not itself level.

The first corners the projector app ever sees are saved as a restore point. "Undo all" in the phone app puts them back.

## Install

### Projector

Turn on debugging once: Settings, Device Preferences, About, press OK on Build seven times. Then Device Preferences, Developer options, USB debugging on.

Build and install from a computer with a JDK and the Android SDK:

```sh
cd projector
./build.sh install <projector-ip>
```

Open **Keystone Lock** on the projector. The first time, it asks "Allow USB debugging?" for the app's own key. Tick **Always allow** and choose **Allow**. The computer is not needed again.

Before calibrating, switch off every automatic correction in Settings, Projector Settings, More Image Correction Settings, Keystone Settings. They overwrite the result if left on.

### iPhone

Open `ios/KeystoneLock.xcodeproj` in Xcode. Under Signing & Capabilities pick your team and change the bundle identifier to one of your own (Apple allows each identifier to be registered by one account only). Then run it on your phone. If you change `ios/project.yml`, regenerate the project with `xcodegen generate`.

## Use

1. Open Keystone Lock on the projector. The pattern appears.
2. Open Keystone Lock on the iPhone and point it at the wall so the whole pattern is in view. It connects by reading the middle code.
3. Tap **Measure**, hold fairly still for a few seconds, read the proposed correction, tap **Apply**.
4. Keep the pattern in view once more while the result is checked.
5. Use **Tilt**, **Size** and **Move** to line the picture up with your screen. The picture stays 16:9 whatever you tap, and the tilt you choose is remembered. The pattern is hidden while you adjust and returns a few seconds after the last tap. **Check** measures the result without changing it.

## Good to know

- Network debugging on Android TV has no password, so anyone on your Wi-Fi can connect to the projector while it is on. Use it on a network you trust.
- The projector app listens on port 8765 only while its screen is open, and every request needs the token shown in the pattern.
- It squares the picture you have and leaves its size about the same. Put the picture roughly where and how big you want it first, with XGIMI's own zoom or manual keystone, then run this to square it.
- If the picture already reaches the edge of what the projector can light, the result is shrunk about its centre until it fits.
- Keystone correction is digital, so it costs some sharpness and brightness. A projector that sits square to the wall needs none.

## Layout

| Folder | What |
|---|---|
| `projector/` | Android app, plain Java, built with the SDK's own tools (no Gradle) |
| `ios/App/` | iPhone app, SwiftUI and ARKit |
| `ios/Core/` | KeystoneCore, the geometry as a pure Swift package |
| `art/` | Icon and TV banner sources (SVG) |
| `docs/images/` | Pictures used in this README |
| `docs/design.md` | Design notes and the facts measured on the Horizon Pro |

## Tests

```sh
cd ios/Core && swift test
```

The tests include a simulated projector turned 14 degrees sideways and 9 degrees up. After solving and rounding to the firmware's step size, the simulated picture is level within 0.15 degrees and within 0.3 percent of 16:9.

## Credits

- `tthumbra/hy300-keystone` did this first for the Magcubic HY300, including the idea of a projector app reaching the projector's own debugging service on localhost.
- `Yuvraj675/projector-control` does camera-based keystone for Hisilicon projectors from an Android phone.
- QR codes are drawn with Project Nayuki's QR Code generator (MIT), in `projector/third_party/`.

No code is taken from the first two.

## License

MIT. See `LICENSE`.

Not affiliated with XGIMI. Names of projectors and firmware are used only to describe compatibility.
