# discordfeed

See your linkshell's **Discord** chat **in-game**, without running the bot yourself.

An admin runs the FFXI Jarvis bot, which re-serves the recent messages from the
linkshell Discord channel on a small web endpoint. This addon polls that endpoint and
shows the messages in a window (and optionally in your game chat log). It is read-only —
it never sends anything to Discord.

## Install

1. Copy the `discordfeed` folder into your Ashita `addons` directory:
   `…\HorizonXI\Game\addons\discordfeed\`
2. In-game, load it:
   ```
   /addon load discordfeed
   ```
   To load it automatically every time, add `/addon load discordfeed` to your
   Ashita boot script (`scripts\default.txt`).

## First-time setup: point it at a host

The addon needs the address of an admin's relay. An admin who runs FFXI Jarvis will
post the current address in the linkshell Discord channel — it looks like:

> 🛰️ **In-game Discord feed is live.** Players can run this in FFXI:
> `/df host abc-def-ghi.trycloudflare.com`

Copy that command and run it in-game once:

```
/df host abc-def-ghi.trycloudflare.com
```

The setting is saved, so you only do this again if the admin's address changes.

> **Why does the address change?** The free Cloudflare tunnel admins use hands out a new
> random address each time the bot restarts. If the feed goes quiet, grab the latest
> `/df host …` line from Discord. If several admins host, you can list them all and the
> addon will fail over automatically:
> ```
> /df host host-a.trycloudflare.com,host-b.trycloudflare.com
> ```

## Commands

| Command | What it does |
|---|---|
| `/df show` / `/df hide` / `/df toggle` | Show or hide the window |
| `/df on` / `/df off` | Echo new Discord messages into your game chat log (on/off) |
| `/df host <list>` | Set the relay host(s), comma-separated |
| `/df interval <sec>` | Polling interval in seconds (default 3) |
| `/df clear` | Clear the message buffer |
| `/df status` | Show current host, watermark, and settings |

## Notes

- **Read-only.** This addon only *reads* Discord chat; it does not post to Discord.
- **Emoji / non-English text** may show as `?` because the FFXI font can't render them.
- The window title and chat tag show the Discord **server name** automatically.
- Requires an admin to be running FFXI Jarvis with the relay enabled. If no host is
  reachable you'll see `[offline]` in the window.
