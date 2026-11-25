# Building Ferry

How to build Ferry (with Ferry Host inside) from source, how the project is laid out,
and how to test it. For what Ferry is and how to use it, see the
[README](README.md).

## Requirements

- A Mac with Apple silicon and macOS 15 or later.
- Xcode with Swift 6.
- To try the apps for real: a second Mac with Apple silicon and macOS 15 or
  later. Without one, use the mock host (see [Tests](#tests)).

## Build

```sh
swift build                 # compile everything
swift test                  # run the unit tests
Scripts/build.sh            # build and sign the apps into build/
```

`Scripts/build.sh` makes `build/Ferry.app` and `build/Ferry Probe.app` (a
test app, see [Tests](#tests)). Ferry Host, the menu bar helper for the Mac
whose windows are shared, is inside Ferry at
`Ferry.app/Contents/Library/LoginItems/Ferry Host.app`, with a bundle
identifier of its own. It runs only after **Share This Mac’s Windows** is
turned on in Ferry's Settings: Ferry then registers it as its login item
(`SMAppService.loginItem`), which starts it now and at every login; off
unregisters and quits it. `Ferry --sharing on|off|status` does the same
from a script. See `Sources/Ferry/Sharing.swift`.

It signs with the first "Developer ID Application" identity in your keychain,
else the first "Apple Development" one. Set `FERRY_SIGN_IDENTITY` to pick
another. With no identity it signs ad-hoc. That works, but macOS ties Ferry
Host's permissions to the signature, and an ad-hoc signature changes with
every build: after each ad-hoc build you have to allow Ferry Host again.

## Install

```sh
Scripts/install.sh              # copies Ferry into /Applications on this Mac
Scripts/deploy.sh <ssh-host>    # copies Ferry to the other Mac over SSH and turns sharing on there
```

`deploy.sh` is optional. You can copy `Ferry.app` to the other Mac any way
you like and turn on **Share This Mac’s Windows** in Ferry's Settings there. If you use it, it
also creates a shared secret and puts a copy on both Macs, so the client can
connect without pairing.

Earlier versions had a separate `Ferry Host.app`. `install.sh` says what to
do when it finds one; `deploy.sh` moves the one in the other Mac's
`~/Applications` (and a Ferry there from before it went into
`/Applications`) to its Trash. Ferry Host keeps its bundle identifier, but
macOS asks for Screen Recording and Accessibility again once it runs from
another place: allow them there again, and remove the old entry from those
lists in System Settings if it is still shown.

## Package for others

`Scripts/package.sh` signs Ferry for distribution, from the inside out, and
makes one disk image, `Ferry-<version>.dmg`, and one Sparkle update feed,
`ferry-appcast.xml`, in `build/dist/`. It needs a Developer ID
certificate and an update key (`Support/Release.conf` says where each setting
goes). With `FERRY_NOTARY_PROFILE` set, it also has Apple notarize them.

Only a build made this way carries an update feed. Any other build has no
updater and sends nothing over the network for updates. Ferry Host never has
one: it is updated with Ferry, which starts a running Ferry Host again after
an update.

## Project layout

| Path | What it is |
|:--|:--|
| `Sources/FerryHost` | Ferry Host, the menu bar helper inside Ferry that runs on the Mac with the windows: capture, the virtual display, input, pairing, the setup window. |
| `Sources/Ferry` | Ferry, the app on the Mac you sit at: the list of Macs and windows, the mirrored windows, the bar outside a window, Dock icons, and the switch that starts Ferry Host. |
| `Sources/FerryKit` | What both ends share: the wire format, pairing, discovery, video encoding, sound, the clipboard, the stage-to-screen mapping, the shared look of the windows. |
| `Sources/FerryClientKit` | What every client shares: the connection to a host, the list of hosts, video decoding, the microphone, the Tailscale link. Also used by the iPhone and iPad app. |
| `Sources/FerryPrivate` | Declarations of the few private macOS interfaces Ferry Host uses (see below). |
| `Sources/FerryDockTile` | One Dock icon for one remote app; Ferry starts it and carries it inside its bundle. |
| `Sources/FerryMock` | A stand-in for a host with made-up windows, for work on a client without a second Mac. |
| `Sources/FerryProbe` | Ferry Probe, a window with known contents that logs every event it receives. |
| `Tests/FerryKitTests` | The unit tests. |
| `Tests/e2e` | Scripted client runs against the mock host. |
| `Scripts/` | Build, install, deploy, package and test scripts. |
| `Support/` | Info.plists, entitlements, icons, localized names, release settings. |
| `website/` | The website, in English and Chinese. |

## Private macOS APIs

Ferry Host uses a few private macOS interfaces, declared in
`Sources/FerryPrivate`. The main one is `CGVirtualDisplay`: the host creates
a virtual display matching the usable area of the client's screen and moves the window onto
it. Because of this, Ferry cannot be on the Mac App Store, and a macOS update
can break it.

## Tests

`swift test` covers the wire format, pairing, the stage-to-screen mapping,
the video's bit rate, sound and microphone handling, and reading Tailscale's
status.

`swift run FerryMock` is a stand-in for a host. It needs no second Mac and no
permissions: it has a few made-up windows and draws what it is sent. To run a
scripted client test against it:

```sh
Scripts/build.sh
Scripts/mock-test.sh Tests/e2e/mock-tiles.json build/test-tiles
```

The script steps are listed at the top of `Sources/Ferry/Automation.swift`.

| Script | What it checks |
|:--|:--|
| `Scripts/mic-mock-test.sh` | The microphone path, against the mock. |
| `Scripts/language-test.sh` | Captures both apps' windows in English and Chinese, light and dark, into `build/evidence/english/`. |
| `Scripts/readme-demo.sh` | Makes the README's animation from pictures of the real client against the mock's demo windows (`FerryMock --demo`); needs ffmpeg. |
| `Scripts/first-use-test.sh` | The first-use screens: the setup window and the client's screens before connecting. |
| `Scripts/update-test.sh` | The automatic update, from one test release to the next, against a feed on this Mac; each release is one disk image and one feed. |
| `Scripts/site-test.sh` | The website, in headless Chrome (needs Node and Chrome). |

**Ferry Probe** is a window with known contents that logs every event it
receives, for tests against a real host.

Logs are in `~/Library/Logs/Ferry/` on each Mac: `host.log` on the host,
`client.log` on the other.

## Mouse-sharing programs

While a window is over, the host's desktop is larger by the virtual display.
Mouse-sharing programs such as Deskflow, Synergy or Barrier place their
screen edges by percent of the whole desktop, so their edges move. Ferry does
not change their settings.

## Website

`website/` holds Ferry's website, in English and Chinese.

```sh
Scripts/site.py            # builds it into build/site/
Scripts/site.py --serve    # builds it and serves it on http://127.0.0.1:4173/
Scripts/site-test.sh       # drives it in headless Chrome
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).
