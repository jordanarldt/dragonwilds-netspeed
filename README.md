# Dragonwilds netspeed mod

A tiny server-side mod for **RuneScape: Dragonwilds** dedicated servers on Linux. It stops NPC updates from stalling for 2 to 4 seconds after every autosave.

Only the server needs it. Players don't install or change anything.

> Unofficial. Not made or endorsed by Jagex.

## Contents

- **[Installation](#installation)**
  - [Run the installer](#run-the-installer)
  - [Check that it works](#check-that-it-works)
  - [Installer options](#installer-options)
  - [Build it yourself](#build-it-yourself)
  - [Install by hand](#install-by-hand) (Docker, hosting panels)
  - [Game updates](#game-updates)
  - [Uninstall](#uninstall)
  - [Without the mod](#without-the-mod)
- **[About the fix](#about-the-fix)**
  - [The problem](#the-problem)
  - [Results](#results)
  - [How it works](#how-it-works)

# Installation

## Run the installer

Download the latest `.tar.gz` from **[Releases](../../releases)** to your Linux (x86-64) server, then run this in the folder you saved it to:

```bash
tar xzf dragonwilds-netspeed-*.tar.gz
cd dragonwilds-netspeed-*/
sudo bash install.sh /path/to/RSDragonwilds
```

The path to the server's `RSDragonwilds` folder is all it needs. It shows what it will change and asks first, then:

- writes the higher limit to the server's config, keeping any other settings in that file
- makes the server load the mod when it starts. If a systemd service runs the server, it finds it and adds a small drop-in file. If not, it creates `start-with-netspeed.sh` next to `RSDragonwilds`, and you start the server with that instead

**Then restart the server.** The installer doesn't do this for you, but it prints the command.

## Check that it works

As the server starts, its output should show:

```
[netspeed-mod] ON: every player gets the server's network speed.
```

When a player joins, the game log (`RSDragonwilds/Saved/Logs/RSDragonwilds.log`) should say `Client netspeed is 1000000`.

`wrong ELF class` warnings from SteamCMD are harmless. It's a 32-bit program, so it skips the mod.

## Installer options

| Option | What it does |
|---|---|
| `--speed N` | Use a different limit, in bytes per second for each player |
| `--service NAME` | Choose the systemd service, if it isn't found by itself |
| `--uninstall` | Remove the mod and its settings |
| `--yes` | Don't ask before making changes |

## Build it yourself

With `gcc` installed, clone this repo on the server and run the installer from there. It builds `netspeed.c` if there's no `netspeed.so` that works on your machine.

The download needs glibc 2.33 or newer (Ubuntu 22.04+, Debian 12+). GitHub builds it from the source in this repo, and you can check that with the [GitHub CLI](https://cli.github.com):

```bash
gh attestation verify dragonwilds-netspeed-*.tar.gz --repo jordanarldt/dragonwilds-netspeed
```

## Install by hand

For Docker, hosting panels and other setups.

1. With the server stopped, create `RSDragonwilds/Saved/Config/LinuxServer/OnlineSubsystemRedpointEOS.ini`. Use this file, not `Engine.ini`. The setting had no effect there.

   ```ini
   [/Script/RedpointEOSNetworking.RedpointEOSNetDriver]
   MaxClientRate=1000000
   MaxInternetClientRate=1000000
   ```

2. Put `netspeed.so` somewhere the server's user can read.
3. Start the server with the environment variable `LD_PRELOAD` set to its full path, for example `LD_PRELOAD=/opt/netspeed/netspeed.so`.

## Game updates

The mod finds the right spot again every time the server starts, so most game updates shouldn't need a new version. If one does, the log says `[netspeed-mod] OFF` with the reason, and the server runs as if the mod weren't there.

## Uninstall

```bash
sudo bash install.sh --uninstall /path/to/RSDragonwilds
```

Then restart the server. If you installed it by hand, remove `LD_PRELOAD` and delete `OnlineSubsystemRedpointEOS.ini`.

## Without the mod

Raise the limit in the server's config (step 1 of [Install by hand](#install-by-hand)), then have each player close the game and add this to `%LOCALAPPDATA%\RSDragonwilds\Saved\Config\Windows\Engine.ini`:

```ini
[/Script/Engine.Player]
ConfiguredInternetSpeed=1000000
ConfiguredLanSpeed=1000000
```

# About the fix

## The problem

Every 5 minutes the server autosaves and sends each player a few hundred KB of character data. Unreal Engine limits how much it sends each player per second (100,000 bytes by default). That one burst uses up the limit, so the server holds back normal updates until it has caught up.

In game, NPCs can freeze and then teleport, and crafting stations can respond late. The server itself is fine, so a faster machine doesn't fix it.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/timeline-dark.png">
  <img alt="Line chart of data sent to one player around an autosave. With the default limit, almost nothing is sent for 2.4 seconds after the save. With the raised limit, updates continue right away at the normal rate." src="images/timeline-light.png">
</picture>

## Results

Two autosaves of similar size, same server and player:

| | Default limit | With the mod |
|---|---|---|
| Data sent by the save | 255 KB | 265 KB |
| Normal updates resume after | **2.7 s** | **0.3 s** |

With the default limit, the wait matches what the limit predicts: the bigger the save, the longer the stall.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/recovery-dark.png">
  <img alt="Scatter chart of seven autosaves. The five with the default limit take 2.7 to 3.8 seconds to recover, close to the predicted line. The two with the raised limit take 0.3 seconds." src="images/recovery-light.png">
</picture>

| Save | Limit (bytes/s) | Data sent | Updates resume after |
|---|---|---|---|
| default-1 | 100,000 | 274 KB | 2.9 s |
| default-2 | 100,000 | 255 KB | 2.7 s |
| default-3 | 100,000 | 350 KB | 3.8 s |
| default-4 | 100,000 | 345 KB | 3.7 s |
| default-5 | 100,000 | 352 KB | 3.6 s |
| config-1 | 1,000,000 (player edited their own config) | 210 KB | 0.3 s |
| mod-1 | 1,000,000 (this mod) | 265 KB | 0.3 s |

**About these numbers:** they come from one server (Google Cloud `t2d-standard-2`, Ubuntu 24.04) with one player online, over seven autosaves. They measure network traffic, not how the game feels: some saves felt smooth even with the default limit. The server also pauses for about 0.13 s while it saves, and this mod doesn't change that. The data and chart script are in [`benchmarks/`](benchmarks).

## How it works

When a player joins, the server uses the lower of two speeds: its own limit, and the one the player's game asks for (100,000 by default). Raising the server's limit alone does nothing, because every player's game still asks for 100,000.

The mod makes the server skip the player's request and always use its own limit. It changes 3 bytes in memory as the server starts, and then it's done.

- It doesn't change game files or saves.
- It doesn't use the network or read player data.
- If it can't find exactly the code it expects, it changes nothing and the server runs normally.

It's one short, commented file: [`netspeed.c`](netspeed.c). The installer is a plain script you can read too: [`install.sh`](install.sh).
