<p align="center"><img src="docs/images/banner.jpg" alt="Raccoon Cleaner: a raccoon holding a steel broom next to the app panel. Memory, CPU and disk in your menu bar."></p>

<p align="center">
  <a href="https://github.com/proSamik/opensource-alternative-memorycleaner/stargazers"><img src="https://img.shields.io/github/stars/proSamik/opensource-alternative-memorycleaner?style=social&label=Star%20this%20repo" alt="Star this repo on GitHub"></a>
  &nbsp;
  <img src="https://visitor-badge.laobi.icu/badge?page_id=proSamik.opensource-alternative-memorycleaner&left_text=Page%20views" alt="Page views">
  &nbsp;
  <a href="https://github.com/sponsors/prosamik"><img src="https://img.shields.io/badge/Sponsor-%E2%9D%A4-db61a2?logo=githubsponsors&logoColor=white" alt="Sponsor on GitHub"></a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2014.4%2B-000000" alt="Platform: macOS 14.4 or later">
  <img src="https://img.shields.io/badge/Swift-native-F05138?logo=swift&logoColor=white" alt="Native Swift">
  <img src="https://img.shields.io/badge/dependencies-0-2ea44f" alt="No dependencies">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-blue" alt="License: AGPL-3.0"></a>
</p>

# Raccoon Cleaner

**An open source alternative to Memory Cleaner.**

See what is using your Mac's memory, CPU and disk from the menu bar, then free up memory and storage. It is a small native Swift app with no dependencies, no account and no network access of its own.

## Demo

<a href="https://www.youtube.com/watch?v=NxMVfLK5al4"><img src="docs/images/demo.jpg" alt="Play the demo video"></a>

<p align="center"><sub>Click to play on YouTube (00:34)</sub></p>

## Screenshots

<table>
  <tr>
    <td align="center" valign="top"><img src="docs/images/panel.png" height="460" alt="The panel: memory split by type, the heaviest apps, load for every CPU core, and disk use"><br><sub>Memory, CPU and disk at a glance</sub></td>
    <td align="center" valign="top"><img src="docs/images/scan.png" height="460" alt="Scan results with Junk Files open: app caches are selected, developer caches are not"><br><sub>Scan: choose what to clean</sub></td>
  </tr>
  <tr>
    <td align="center" valign="top"><img src="docs/images/confirm.png" height="460" alt="The panel asks before cleaning and says that junk is deleted for good"><br><sub>Nothing is removed before you confirm</sub></td>
    <td align="center" valign="top"><img src="docs/images/cleaning.png" height="460" alt="A progress bar with the name of the item being cleaned"><br><sub>Progress while it cleans</sub></td>
  </tr>
</table>

<sub>Real app windows, filled with demo data.</sub>

## Features

- **Memory:** app, wired, compressed, cached and free memory, plus swap
- **Out of your way:** click the menu bar icon to open or close the panel. It never takes the keyboard from the app you are in, and it goes away when you type somewhere else or click outside it twice. In window mode it always stays
- **Menu or window:** open it under the icon, or as a window in nine positions or wherever you drag it, in front of other windows if you like
- **Desktop widget:** memory, CPU and disk in two sizes. Right-click the desktop, choose Edit Widgets and search for Raccoon, then drag it wherever you like

  <img src="docs/images/widget.png" width="520" alt="The desktop widget in its small and medium sizes: rings for memory, CPU and disk">

- **Heavy apps:** each app's helper processes are added together, sorted by memory or CPU, in a list that scrolls. Click an app to get its Quit and Force buttons
- **Free Up Memory:** one click, or automatic above a level you choose
- **CPU:** load for every core, and load average
- **Disk:** finds junk, duplicates, large and old files, and app sizes
- **Opens at login:** on by default, with a switch in the settings
- **Tools menu:** opens [Mole](https://mole.fit) (`mo clean`, `mo optimize`, `mo purge`, `mo uninstall`, `mo analyze`) and `htop` in your terminal, if installed. `mo clean` also has a button next to **Scan Again**
- **Icon position:** move the icon to either end of the menu bar, so the notch does not hide it

## Install

**[Download the latest version](https://github.com/proSamik/opensource-alternative-memorycleaner/releases/latest)**, open the `.dmg` and drag Raccoon Cleaner to Applications. It runs on Apple silicon and Intel, and is signed and notarized by Apple. It is not on the Mac App Store, because apps there are not allowed to clean other apps' caches.

Or build it from source. You need macOS 14.4 or later and the Xcode command line tools (`xcode-select --install`):

```sh
git clone https://github.com/proSamik/opensource-alternative-memorycleaner.git
cd opensource-alternative-memorycleaner
./build.sh
open "build/Raccoon Cleaner.app"
```

Allow Full Disk Access (the gear button has a shortcut) if you want scans to include the Trash and protected folders.

## Performance

Measured on a MacBook Air M2 with 24 GB of memory:

| | |
| --- | --- |
| Memory, after launch | about 12 MB |
| Memory, panel open | 30 to 40 MB |
| Memory, panel closed again | about 30 MB |
| App size | 2.3 MB |
| Full storage scan | about 8 seconds, on a 494 GB disk |

## How it works

| What | How |
| --- | --- |
| Memory | `host_statistics64`, counted like Activity Monitor: app + wired + compressed |
| CPU | `host_processor_info` |
| Apps | `proc_pid_rusage`. Processes owned by root are not readable without sudo |
| Disk | `statfs`, as in `df` |
| Scan | `getattrlistbulk` on all cores |
| Duplicates | same length, then same edges, then same SHA-256. APFS clones and hard links are left out because deleting them frees nothing |

**Free Up Memory** briefly allocates memory so that macOS drops its file caches, then releases it. It stops if the system starts swapping or memory pressure becomes critical. macOS also drops these caches by itself when it needs to, so quitting a heavy app is what really gives you more memory.

## What gets deleted

- Nothing is removed before you confirm.
- App caches and logs are deleted for good. They are selected after a scan, and each list shows how much of it is selected. After a clean, nothing is selected. Apple's own caches and the caches of running apps are skipped. Running apps are matched by bundle ID and name, so quit an app first if its cache folder is called something else.
- Developer caches and the Trash are listed but not selected.
- Duplicates, large files and apps go to the Trash. Each duplicate is compared with its original again first.

A duplicate inside a project folder may still be needed by that project, so look at the path before you select it.

## Command line

```sh
"build/Raccoon Cleaner.app/Contents/MacOS/Raccoon Cleaner" --stats   # current numbers
"build/Raccoon Cleaner.app/Contents/MacOS/Raccoon Cleaner" --scan    # list what a scan finds, deletes nothing
"build/Raccoon Cleaner.app/Contents/MacOS/Raccoon Cleaner" --free    # free up memory
./test.sh                                                            # test cleaning in a temporary home folder
```

## More apps

- [Mirror Howl](https://github.com/proSamik/mirror-howl): mirror and control your iPhone, iPad or Android device from your Mac.
- [Panda Stream](https://github.com/proSamik/panda-stream): turn an iPad Pro into a live-streaming studio.
- [Eagle Mirror](https://github.com/proSamik/opensource-alternative-handmirror): check your camera from the menu bar.

## For maintainers

[Make a release](docs/RELEASING.md)

## License

[AGPL-3.0](LICENSE). Not affiliated with Nektony or Mole.
