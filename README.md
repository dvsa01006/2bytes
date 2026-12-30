> [!WARNING]
> **Do not change a standard G7 Pro dongle with 0.5.5 unless it runs firmware 1.5.2.**
>
> This applies to any other original 1.x version, for example 1.4.6, 1.4.7, 1.5.3, 1.5.5 or 1.5.7. The app may erase the original firmware, and it has no file to bring it back. **Factory** installs 1.5.2; it does not restore the version your dongle came with.
>
> To see the version, turn the controller off, plug the dongle into the Mac and tick any Xbox. The dongle step shows it, for example "Dongle 1.5.3". Do not click **Set Up the Dongle**.
>
> Some newer dongles also have a different chip key. The dongle firmware in this app is not made for them.
>
> The iOS mode changes only the controller, so this warning does not apply to it. A fix is being reviewed. See [issue #1](https://github.com/dvsa01006/2bytes/issues/1).

# 2bytes

**English** · [Русский](README.ru.md)

Sets up the **GameSir G7 Pro** and **G7 Pro Wuchang** from a Mac: the controller for a Mac and an iPhone over Bluetooth, the dongle for Xbox One, Series and Xbox 360, and both back to the retail firmware. Everything it needs is inside the app.

The name comes from the first trick: firmware 5.4.4 contains a complete Xbox mode for Bluetooth but resets it at every start, and two bytes keep it on.

> **Beta.** Tried on one set, by one owner. On it 0.5.5 has turned the Mac and iPhone mode off and on again, and 0.5.4, with the same writing code, has changed the dongle from the Xbox 360 mode to Wuchang 5.2.1 and back. The rest was done with earlier versions. Paths marked "simulator only" below have never been run on a real device. You change the firmware at your own risk and can break the controller or the dongle. Unofficial: not affiliated with GameSir, Microsoft or Apple.

## What works

| | Tried on a real device | Simulator only |
|---|---|---|
| Mac and iPhone over Bluetooth, on and off | Controller with 5.4.4 | Controller with 2.4.4 or any other 2.x or 5.x |
| Dongle for Xbox 360 | A dongle with Wuchang 5.2.1, there and back | Every other dongle |
| Dongle for Series and One | Series S, with the Xbox 360 version | The Wuchang 5.1.9 version, and Xbox One |
| Retail firmware, controller 2.4.4 and dongle 1.5.2 | One set | Every other set |
| Colour in Nexus | White | The other colours |

**Fits:** G7 Pro (firmware 2.x, dongle 1.x) and G7 Pro Wuchang (5.x). **Refused before the first write:** Zenless Zone Zero, G7 SE and every other model, and any loader the app does not know. USB does not tell the batch of the board, so nobody can promise that every G7 Pro fits.

The Xbox 360 also needs BadAvatar or FreeBoot and the [USB Multi-Hub X360](https://github.com/FirmshiftLabs/USB-Multi-Hub-X360/releases) plugin.

## How to use it

You need a Mac with Apple silicon, macOS 14 or later, and a USB-C data cable. The battery should be above 30%.

1. Open 2bytes and tick where you want to play. For an Xbox the dongle comes first: turn the controller off, plug the dongle in and click **Set Up the Dongle**. The app says when to replug it. Then comes the controller, as below.
2. Click the button of the controller step, for example **Turn On the Mode for Mac and iPhone**, and enter your Mac password.
3. Unplug the dongle from the Mac. Set the controller to dongle mode with the switch on the back, not Bluetooth. Turn the controller off. Hold **Xbox** and **Menu (≡)**, plug in the cable at once and keep holding both buttons for 5 seconds. The lights stay off.
4. If macOS asks about a removable volume, click **Allow**. If it says that the disk is unreadable, click **Ignore**, never Initialize.
5. Wait until the app says that it is done. Do not unplug the cable.
6. For a Mac or an iPhone, set the switch on the back to Bluetooth, forget the old device on the Mac and connect **Xbox Bluetooth Gamepad**.

A finished step has a green check mark and does not open. **Turn the mode off** next to it makes the controller connect as it did before. A status is shown only while the device is connected. Over Bluetooth the app sees the mode itself. The cable does not tell it, so the app shows what it wrote last.

**Factory** installs one known retail version. Your set may have been sold with another one. Say which one you bought. An ordinary G7 Pro gets controller 2.4.4 and dongle 1.5.2; such a pair works with an Xbox by cable only. A Wuchang set gets 5.4.4 and the Wuchang dongle firmware.

## Colour

GameSir Nexus picks its picture by the USB number, which the controller keeps apart from its firmware. This is optional. Open **More options** (in every choice except iOS), choose a colour and click **Write the Colour to the Controller**: turn the controller off, press the D-pad up-left and plug in the cable while holding it. According to the firmware code, the dongle takes its number from the controller when they connect.

The list holds only colours with a known number. The picture on top of the window is detected and changes after the colour is written. The previous record is saved to the journal first, and four bytes change. White is tested on a real set: Nexus shows it by cable and through the dongle. If Nexus offers another firmware, decline.

The app is not notarised, and it asks for your Mac password to write to the controller. Download it only from the releases of this repository and compare the SHA-256. If macOS refuses to open it, use System Settings → Privacy & Security → Open Anyway, or build it yourself.

If the controller stays dark, hold the **Reset** button in the hole on the back with a paper clip for 10 seconds and press Xbox.

## How it stays safe

- The memory of the controller is read twice and saved to your Mac before any change. **The app makes no full copy of the dongle**, only checksums.
- Everything the app writes is checked by SHA-256. An unknown firmware the device came with may stay as the spare if it is complete. Turning the Bluetooth mode on keeps the version line, 2.x or 5.x, so the controller still fits its dongle.
- The order of writing keeps one complete firmware in the controller at every moment, and so it does in the dongle. If the dongle holds only one, a known spare is written and proven before the running one is switched off.
- Before anything near a boundary is erased in the dongle or in either area of the controller, the app tests in memory that is not in use, far from the loader, how much one erase command clears. If it is more than expected, the app stops.
- Before the dongle is changed, checksums of its loader and running firmware are kept on your Mac. They are compared before and after every step.
- The page that makes a firmware valid is written last, after all other memory has been verified. On the simulator, pulling the cable at every tested moment left a complete firmware.
- The loader and the settings are never written.

No method is free of risk: if a firmware starts and then hangs, the device might not be reachable again. A dongle that holds nothing but the Xbox 360 firmware cannot be changed from a Mac; the app refuses it.

## The two bytes, and the four

**5.4.4.** Offsets are from the header of the program area, in the decoded program.

| Offset | Stock | Changed | Meaning |
|---|---|---|---|
| `0xD42B` | `06` | `0A` | `if mode == 3` becomes `if mode == 5` |
| `0xD441` | `23` | `25` | `mode = 3` becomes `mode = 5` |

**2.4.4** still accepts a saved Xbox mode, so four bytes make it the only one:

| Offset | Stock | Changed | Meaning |
|---|---|---|---|
| `0xC217` | `23` | `25` | nothing saved: `mode = 3` becomes `mode = 5` |
| `0xC25E` | `59 28` | `49 20` | saved modes `3, 5, 6` become `5` only |
| `0xC271` | `23` | `25` | any other saved mode: `3` becomes `5` |

Three checksums in the header change too. In mode 5 the controller introduces itself as `045E:02FD`. By its code, 2.4.4 also switches to this mode when Xbox + B are held for about 10 seconds in Bluetooth mode, and back with Xbox + A held for about 5. This has not been tried.

## What the app carries

| File | What it is |
|---|---|
| `G7Pro-2.44.ufw`, `G7Pro-dongle-1.52.ufw` | Retail firmware by GameSir |
| `G7ProW-5.44.bin` | Wuchang controller firmware 5.4.4 by GameSir, read from a controller, without settings |
| `00.ufw` | Wuchang dongle firmware 5.1.9 |
| `61.ufw` | The Xbox 360 variant of it, 6.19, from the Firmshift package. Not an official GameSir release |
| `br23loader.bin` | A small program that gives access to the controller's memory, from [kagaimiq/jl-uboot-tool](https://github.com/kagaimiq/jl-uboot-tool) |

These files and the pictures of the controllers belong to their authors and are **not** covered by the licence of this code. They are not in the source tree. `firmware.sha256` lists their checksums. GameSir's own Windows tools are linked on its [support page](https://gamesir.com/support/manuals/gamesir-g7-pro-wuchang-wireless-controller).

## Build

Xcode Command Line Tools are enough.

```sh
bash test.sh
bash build.sh build               # without firmware, dongle locked
bash build.sh build FIRMWARE_DIR  # with the files from firmware.sha256
```

The tests use a simulated controller and dongle and never open a USB device.

## Reporting a problem

Attach the journal from **Info → Copies and Journals**: `journal-….log` or `receiver-….log`. It lists the steps, but after an error it may hold a short answer of the device, so look through it first. Do not attach `controller-colour-….log`: it holds a record from your controller. Do not attach `.bin` or `.ufw` files: they hold the memory of your devices and the vendor's firmware.

## Thanks

[jl-uboot-tool](https://github.com/kagaimiq/jl-uboot-tool) and [gamesir-g7-pro-xbox-wireless](https://github.com/MowTC/gamesir-g7-pro-xbox-wireless) (both MIT) and [gamesir-g7pro-re](https://github.com/christian-ehrisman/gamesir-g7pro-re) for documenting the boot mode.

The code is under the [MIT License](LICENSE).
