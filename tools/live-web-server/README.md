# Live Web Server

A web page for your controller script or add-in on the MPC, without a server of your own. One small server runs for all of them, on port
8616. It knows nothing about the pages: every add-in folder with a `web.conf` is an app with its own address.

```
http://<address of the MPC>:8616/            the page of the only app, or a list of all
http://<address of the MPC>:8616/<id>/       the page of one app, <id> is the name of its add-in folder
```

> After the installation only the MPC itself can open the pages, until you [allow it on the MPC](#who-can-open-the-pages). There is no
> password: everybody in the network can use them then.

## Who can open the pages

After the installation the MPC asks on its own screen, as soon as a script that uses the server runs (the [Live Web Mixer](https://github.com/JoeKays/mpc-live-web-mixer) or
[OXI E16 for MPC](https://github.com/JoeKays/mpc-oxi-e16)):

- **OK**, and once more in a second window: everybody in the network can open them, for tablets and phones. The MPC then shows the address.
- **The button MENU**: they stay closed, and it does not ask again.
- No answer: the window closes after a minute, they stay closed, and it asks again at the next start.

To change it later: `/data/mpc-addins/live-web-server/live-web-server.conf`, read when the MPC starts, and an update keeps it. `bind=127.0.0.1` is closed, `bind=0.0.0.0` open.
Without the line `asked=1` the MPC asks again, as long as they are closed. Over SSH:

```
sed -i 's/^bind=.*/bind=0.0.0.0/' /data/mpc-addins/live-web-server/live-web-server.conf && systemctl restart acvs     # restarts MPC, save first
```

Closed, they can still be reached from a computer with `ssh -N -L 8616:127.0.0.1:8616 root@<address of the MPC>` at `http://localhost:8616/`.

With [MPC Gateway](https://github.com/jacob-sabella/mpc-addin-gateway) in front the pages get a password and HTTPS; put these into your
`addin.manifest`, so it finds yours:

```
ADDIN_WEB_PORT=8616
ADDIN_WEB_PATH=/<id>/
```

> **Do not install it next to mpc-oxi-e16 v1.9.3 or older.** Those bring a web server of their own on the same port. Update to [v2.0.0](https://github.com/JoeKays/mpc-oxi-e16/releases/latest) with its `OXIE16Setup` first, that one works with it.

## Works together with

This is one of seven projects for the MPC. Take only what you need, they find each other. All are in the [Open MPC catalog](https://open-mpc.github.io/).

| Project | What it does | Needs |
| --- | --- | --- |
| [Live Track Recorder](https://github.com/JoeKays/mpc-live-track-recorder) | an insert that records tracks live, one file each | - |
| [Live Output Recorder](https://github.com/JoeKays/mpc-live-output-recorder) | records the outputs live, and gives mixer and E16 their meters | - |
| [Live Web Mixer](https://github.com/JoeKays/mpc-live-web-mixer) | mixer and clips of the MPC in a browser | Live Library, Live Web Server |
| [OXI E16 for MPC](https://github.com/JoeKays/mpc-oxi-e16) | the OXI E16 as a controller for mixer and Q-Links | Live Library |
| [Live Web E16](https://github.com/JoeKays/mpc-live-web-e16) | the layout editor for the OXI E16, in a browser | Live Web Server |
| [Live Library](https://github.com/JoeKays/mpc-live-library) | what the script API of the MPC does not offer, for scripts | - |
| **Live Web Server** (this one) | one web server for the pages of all of them | - |

## Make an app

Put these into your add-in folder, `/data/mpc-addins/<id>/` (all files side by side, as `ADDIN_FILES` of the Open MPC installer wants it):

- `index.html` and what belongs to it: `.html`, `.js`, `.css`, `.svg`, `.png`, `.jpg`, `.ico`, `.woff2`, `.webmanifest`. Nothing else is served.
- `web.conf`:

```
name = My app
# optional, all of these
log = MYAPP
file settings = /nvme/MPC Documents/Devices/MyApp/settings.json | my-app-settings
dir presets = /nvme/MPC Documents/Devices/MyApp | preset-
```

| Line | Meaning |
| --- | --- |
| `name` | shown in the list |
| `file <name> = <path> \| <text>` | the page may read and replace this JSON file, up to 64 KB, 8 files. A new one has to begin with `{` and contain the text |
| `dir <name> = <folder> \| <begin>` | the page may see the names of the files that begin like this, 4 folders |
| `log` | your script writes `[MYAPP] ...` to the journal; `api/log` shows these lines |
| `hide` | lines `api/log` leaves out (`grep -E`) |
| `moved` | the id of another app. This one is only an old address: every link leads to the same place there, and it is in no list |
| `plugin` | the folder of a VST2 plugin that belongs to it, `api/log` warns about a second copy on a drive |

A new app and a changed `web.conf` count at once, no restart.

There is a small one to start with in [`example/`](https://github.com/JoeKays/mpc-live-web-server/tree/main/example).

## The script

The server needs nothing else. For the way between page and script there is `live-web-server.lua`, which uses the [Live Library](../live-library/README.md), as the Lua of
the MPC cannot read files. Copy both closures into your script.

```lua
local web = webserver(livelib, "myapp")

-- some seconds after the start, not in OnLoad
log(select(2, web.start()))                       -- finds the server, or starts it
web.ask(log)                                      -- asks on the MPC who may open the pages, if nobody has answered yet

-- in the timer
web.step()                                        -- shows the windows on the MPC, at every call
if web.watched() then                             -- somebody has the page open; asking twice a second is enough
  for _, x in ipairs(web.take()) do               -- what was done there: { kind, key, value }
    if x[1] == "=" and x[2] == "volume" then ... end
  end
  web.send('{"volume":0.5}')                      -- the picture, one line of JSON, at most 32000 bytes
end
```

Without the server `start` returns `false` and the rest does nothing, so a script can treat the page as an extra.

## The page

Addresses without a slash in front, so the page finds its own app: `new EventSource('api/events')`.

| Address | |
| --- | --- |
| `GET api/events` | every picture as a server-sent event, up to 25 a second; the last one at once |
| `GET api/live` | the last picture |
| `POST api/do` | lines for the script, see below. What it does not take within a second is dropped |
| `GET`, `PUT api/file/<name>` | a file from `web.conf`. `PUT` needs `If-Match` with the `ETag` of the version you know, or `If-None-Match: *` for a new one; 412 = somebody else was faster. The one before stays as `.bak` |
| `GET api/dir/<name>` | file names as a JSON list |
| `GET api/log` | versions and messages as text. With a `build.txt` in the folder (first line the version, then `<sha256> <path>`) it checks every file |
| `GET api/info` | `{"app":"<id>","api":1}` |
| `GET api/ports` | the MIDI ports by the numbers the MPC uses |
| `GET /api/info` | all apps (not behind MPC Gateway) |

A line of `api/do` is one of these, at most 63 bytes of text and 23 of key:

| Line | |
| --- | --- |
| `+<key> <number>` | the numbers of one key add up until the script takes them: a knob |
| `=<key> <text>` | only the newest of a key counts: a fader |
| `!<text>` | every single one counts: a button |

Pages from elsewhere cannot use the API, except through MPC Gateway from its own address, and from the reader's own computer (`http://localhost`), for development.

## Install, build and test

Unpack the zip of a [release](https://github.com/JoeKays/mpc-live-web-server/releases) on the MPC and run `sh install.sh` in its folder over SSH
(`sh uninstall.sh` removes it again); `INSTALL.md` in the zip has the details. 

It is an add-in in `/data/mpc-addins/live-web-server/`. The MPC loads `live-web-server.so`, which does one thing: it starts the program next to
it. That is a process of its own and runs as root, like everything the MPC starts. On the Live III add-ins are not loaded after a reboot, unless
the patch *restore addins after a reboot* of OpenMPC is installed. Without it the first script with a page starts the server.

```
sh build.sh              # for this computer, with "arm64" for the MPC (docker)
bash test_starter.sh     # after build.sh, in its repository there is test_server.sh too
build/live-web-server -f -a <folder with app folders> -d /tmp/live-web-server        # try a page on a Linux computer
```

## Not from Akai

No software or firmware of Akai Professional or inMusic is in this repository. This project is not connected with Akai Professional or inMusic and not
endorsed by them. Akai Professional and MPC are trademarks of inMusic Brands, Inc.
