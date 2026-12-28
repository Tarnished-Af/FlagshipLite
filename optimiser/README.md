# FlagshipLite Optimiser

A small, separate KernelSU module that makes supported Galaxy phones do less wasted work. It does not change animations or their speed, and it does not need FlagshipLite.

- **Smoother quick panel:** it stutters less when it opens.
- **One-tap optimiser:** compiles your apps ahead of time and turns off extras you probably never use.

> [!WARNING]
> **Supported firmwares (auto-detected at flash time):**
> - `SM-A366E`: `A366EXXUCDZIF` (tested on phone)
> - `SM-A366B`: `A366BXXUCDZIF`, `A366BXXSDDZK4` (verified on computer only; not tested on a phone yet)
> - `SM-M366B`: `M366BXXU8CZJ5` (verified on computer only; not tested on a phone yet)
>
> The installer stops on any other firmware.

## One-tap optimiser

Open the module's screen in KernelSU Manager.

| | What it does |
| --- | --- |
| **Optimise** | Asks Android to compile the most used code of your apps, so they can open faster, and turns off the extras below. The first run can take about 10 minutes; you can leave the screen. |
| **Extras** | 9 apps for ads, app suggestions and usage reports, each with its own switch. |
| **Wi-Fi** | Stops scanning for networks while Wi-Fi is off. |
| **Background activity** | You choose which of your apps may not run in the background. They still open normally, but may not notify you. |
| **Undo all changes** | Puts back what was changed on this screen. Removing the module does the same. |

Nothing is uninstalled and no app data is deleted. Knox, Samsung's finance apps and the FlagshipLite apps are never turned off or stopped in the background.

Android compiles only code it has seen you use, so run it after a few days with new apps. In one test with 80 apps, seven timed apps opened about 15% faster in total; some did not change.

## Smoother quick panel

Measured on an `SM-A366E` (`A366EXXUCDZIF`) with FlagshipLite, three runs of eight openings each, after a soft reboot:

| Quick panel | Stock | Module 1.1 | Module 1.2 |
| --- | --- | --- | --- |
| Slowest 1% of frames | 73 to 85 ms | 48 ms | 48 ms |
| Late frames | 13.2% | 11.9% | 10.7% to 11.5% |
| Main thread work per opening | 817 ms | 755 ms | 727 to 731 ms |

It changes five places in System UI's code and trims noisy quick-panel logs:

- **Tiles stay ready.** Stock drops the tile icons and marks the tiles inactive each time the panel closes, then loads and redraws them on the next swipe. (`QuickSettingSceneViewModel.isPresenting`)
- **No call traces for debug notes.** Four methods worked out "who called this" only to write it into a log. (`QuickPanelLoggerHelper`, `QSAnimView`, `SecPanelSplitHelper`, `SecQSPanel`)
- **Quieter quick-panel logs.** At rooted boot (`boot-completed.sh`), sets non-persistent per-tag `log.tag.<TAG> E` properties on 17 noisy UI/quick-panel tags (`QuickPanelLog`, `PanelSplitOpenAnimator`, etc.), leaving `zygote` and global logging untouched. Clears automatically on a cold reboot.

## Install

You need root with [DFRoot](https://github.com/diabl0w/DFRoot), KernelSU and [Hybrid Mount](https://github.com/Hybrid-Mount/meta-hybrid_mount) in OverlayFS mode, as in the [main README](../README.md#what-you-need), and 2 GB of free space.

1. Flash the zip in KernelSU Manager. Keep the screen on: it compiles System UI on the phone, which can take a few minutes.
2. When it says "Ready", soft reboot from KernelSU Manager.
3. Do not restart the phone in the first 90 seconds, or the module counts the start as failed.

After a normal restart the phone runs stock System UI. Run DFRoot, then soft reboot, to get the module back.

An update takes over the compiled System UI if its changes are the same. If the installer asks for it, turn the module off and soft reboot first.

## When it switches itself off

The next soft reboot is then stock, and the module's description in KernelSU Manager says why:

- a start did not finish, or System UI restarted in its first minute;
- Android was updated, or no longer uses the compiled code: flash the module again.

If the screen stays black, hold **Power + Volume Down** until the phone restarts with stock System UI.

## How it works

The zip has no Samsung app in it. `patches/<FIRMWARE>.txt` lists the positions and bytes to change for each supported firmware, with the original bytes only as a check. While flashing, the module copies the phone's own `SystemUI.apk`, checks the SHA-256 of the code before and after the change, and compiles the copy with the phone's own `dex2oat64`. It installs only if Android confirms that it would use the compiled code.

The copy no longer matches Samsung's signature. The tested firmware accepts that for an app on the system partition.

## Build

```sh
./optimiser/build.sh --out DIR      # needs zip
sh optimiser/tests/switch_off.sh    # tests the start scripts on a computer
sh optimiser/tests/optimiser.sh     # tests the optimiser on a computer
sh optimiser/tests/patches.sh       # checks all firmware patch files
```

`prebuilt/tool.dex` is compiled from [`src/Tool.java`](src/Tool.java); set `R8_JAR` to build it again. [`src/make_patch.py`](src/make_patch.py) writes a firmware patch file from your own copy of System UI's code.
