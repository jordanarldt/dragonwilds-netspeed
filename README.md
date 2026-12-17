# Dragonwilds netspeed mod

A tiny server-side mod for **RuneScape: Dragonwilds** dedicated servers on Linux. It stops NPC updates from stalling for 2 to 4 seconds after every autosave.

Only the server needs it. Players don't install or change anything.

> Unofficial. Not made or endorsed by Jagex.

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

It's one short, commented file: [`netspeed.c`](netspeed.c).

## Install

You need a 64-bit Linux (x86-64) server and `gcc`.

**1. Raise the server's limit.** With the server stopped, create `RSDragonwilds/Saved/Config/LinuxServer/OnlineSubsystemRedpointEOS.ini`:

```ini
[/Script/RedpointEOSNetworking.RedpointEOSNetDriver]
MaxClientRate=1000000
MaxInternetClientRate=1000000
```

Use this file, not `Engine.ini`. The setting had no effect there.

**2. Build the mod:**

```bash
gcc -O2 -fPIC -shared -Wall -o netspeed.so netspeed.c
```

**3. Load it when the server starts.** Put `netspeed.so` somewhere the server's user can read, then set `LD_PRELOAD` to its full path.

With systemd, run `sudo systemctl edit your-server.service` and add:

```ini
[Service]
Environment=LD_PRELOAD=/opt/netspeed/netspeed.so
```

With a start script, add this before the line that starts the server:

```bash
export LD_PRELOAD=/opt/netspeed/netspeed.so
```

**4. Restart the server and check it.** The server's console output should show:

```
[netspeed-mod] ON: every player gets the server's network speed.
```

When a player joins, the game log (`RSDragonwilds/Saved/Logs/RSDragonwilds.log`) should say `Client netspeed is 1000000`.

`wrong ELF class` warnings from SteamCMD are harmless. It's a 32-bit program, so it skips the mod.

## Game updates

The mod finds the right spot again every time the server starts, so most game updates shouldn't need a new version. If one does, the log says `[netspeed-mod] OFF` with the reason, and the server runs as if the mod weren't there.

## Uninstall

Remove the `LD_PRELOAD` line and restart the server. To undo the limit too, delete `OnlineSubsystemRedpointEOS.ini`.

## Without the mod

Do step 1 on the server, then have each player close the game and add this to `%LOCALAPPDATA%\RSDragonwilds\Saved\Config\Windows\Engine.ini`:

```ini
[/Script/Engine.Player]
ConfiguredInternetSpeed=1000000
ConfiguredLanSpeed=1000000
```
