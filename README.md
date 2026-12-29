<img src="docs/icon.png" width="128" alt="Raccoon Cleaner icon">

# Raccoon Cleaner

A small, native macOS menu bar app that shows memory, CPU and disk use, and frees memory and storage. An open source alternative to Memory Cleaner, written in Swift with no dependencies.

## Features

- **Memory:** app, wired, compressed, cached and free memory, plus swap
- **Heavy apps:** each app's helper processes are added together, sorted by memory or CPU, with Quit and Force buttons on hover
- **Free Up Memory:** one click, or automatic above a level you choose
- **CPU:** load for every core, and load average
- **Disk:** finds junk, duplicates, large and old files, and app sizes
- **Tools menu:** opens [Mole](https://mole.fit) (`mo clean`, `mo optimize`, `mo purge`, `mo uninstall`, `mo analyze`) and `htop` in your terminal, if installed

## Build

Needs macOS 14.4 or later and the Xcode command line tools.

```sh
./build.sh
open "build/Raccoon Cleaner.app"
```

Allow Full Disk Access (the gear button has a shortcut) if you want scans to include the Trash and protected folders.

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
- App caches and logs are deleted for good. They are ticked by default. Apple's own caches and the caches of running apps are skipped.
- Developer caches and the Trash are listed but not ticked.
- Duplicates, large files and apps go to the Trash. Each duplicate is compared with its original again first.

A duplicate inside a project folder may still be needed by that project, so look at the path before you tick it.

## Command line

```sh
"build/Raccoon Cleaner.app/Contents/MacOS/Raccoon Cleaner" --stats   # current numbers
"build/Raccoon Cleaner.app/Contents/MacOS/Raccoon Cleaner" --scan    # list what a scan finds, deletes nothing
"build/Raccoon Cleaner.app/Contents/MacOS/Raccoon Cleaner" --free    # free up memory
./test.sh                                                            # test cleaning in a temporary home folder
```

## License

AGPL-3.0. Not affiliated with Nektony or Mole.
