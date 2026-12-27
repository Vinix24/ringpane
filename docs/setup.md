# Setup

`mac/ringpane check` tells you which tools, audio devices and settings are still missing. It does not look at the service, `tailscale serve`, the pairing or the microphone permission.

## 1. The tools

```bash
brew install tmux switchaudio-osx blackhole-2ch
git clone https://github.com/Vinix24/ringpane && cd ringpane
```

All commands below run in that folder. Restart the Mac if `SwitchAudioSource -a` does not list `BlackHole 2ch` yet.

Open Xcode once, accept the license and let it install the iOS platform. Does a script say later that it cannot find Xcode? Then run `sudo xcode-select -s /Applications/Xcode.app`.

Install [Tailscale](https://tailscale.com/download) on the Mac and on the iPhone, with the same account. Turn on [HTTPS certificates](https://tailscale.com/kb/1153/enabling-https) in the admin console.

Type `tailscale version`. Is that command not found? The Mac app does not put it on your path by itself. This does:

```bash
echo 'alias tailscale=/Applications/Tailscale.app/Contents/MacOS/Tailscale' >> ~/.zshrc && source ~/.zshrc
```

## 2. The second audio driver

Claude Code speaks into BlackHole 2ch. For its microphone you need a second driver, because one BlackHole is a microphone and a loudspeaker at the same time. macOS then recognises your voice as something it just played itself and removes it as echo. The agent hears nothing. The second driver is the same BlackHole, built as two separate devices.

```bash
scripts/build-driver
```

It builds the driver and prints the command that installs it. You run that one yourself, because it asks for your password. It interrupts all sound on the Mac for a moment. Afterwards `SwitchAudioSource -a` lists `RingpaneMic ` (with a space at the end, that belongs to the name) and `RingpaneMic Mirror`.

All devices must run at 48,000 Hz. That is the default. You can see it in Audio MIDI Setup.

## 3. The line

```bash
scripts/build-line
open -a ~/Applications/RingpaneLine.app --args permission
```

macOS now asks whether RingpaneLine may use the microphone. Say yes. That "microphone" is BlackHole, so the voice of your agent. The program that Claude Code runs in, such as Terminal or iTerm, needs that permission as well.

Do you have an Apple developer certificate? Then use `SIGN_WITH="Apple Development: ..." scripts/build-line`. macOS then does not ask again after an update.

## 4. The settings

```bash
mkdir -p ~/.config/ringpane
cp docs/config.example.json ~/.config/ringpane/config.json
```

| Field | What it is |
|---|---|
| `agents` | who can be called. `id` is one word in lowercase letters or dashes, `tmux` the name of the tmux session. One Claude Code session per tmux session |
| `agents[].cwd` | the folder the session must work in. If it works somewhere else, the call does not go through |
| `agents[].start` | the command that starts the session when it is asleep. Without it, a sleeping agent cannot be called. Start it yourself once, because Claude Code asks whether you trust a new folder. The command must make a new tmux session: if one with that name is still open without Claude, the call does not go through |
| `never` | an id, the name of a tmux session (`client-*` works) or a folder. Whatever is on this list cannot be called, also when it is in `agents` |
| `language` | the language of the switchboard, `en` or `nl` |
| `voice` | the macOS voice of the switchboard, like `"Samantha"`. See `say -v '?'`. In System Settings, Accessibility, Spoken Content you can download better sounding ones |
| `claude_dirs` | where Claude Code keeps its files. Only needed if you use `CLAUDE_CONFIG_DIR` |
| `claude_output`, `claude_input`, `line_output` | the audio devices, if yours have other names |
| `line_app` | the full path of RingpaneLine.app, if `build-line` did not put it in `~/Applications` |
| `http_port`, `audio_port` | 10990 and 10991 |

## 5. So your agents can transfer you

Put `ringpane` on your path, and allow three commands in `~/.claude/settings.json`:

```bash
mkdir -p ~/.local/bin && ln -s "$PWD/mac/ringpane" ~/.local/bin/
ringpane check
```

Is `ringpane` not found? Then that folder is not on your path yet:

```bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc && source ~/.zshrc
```

```json
{"permissions": {"allow": ["Bash(ringpane connect:*)", "Bash(ringpane list)", "Bash(ringpane hangup)"]}}
```

Without that rule Claude Code asks for permission in the middle of your call, and you are not there to click. You can always transfer with the button in the app. When the service cannot find `ringpane`, the agent tells you to use it.

## 6. The service

```bash
tailscale serve --bg --https=8443 http://127.0.0.1:10990
ringpane serve
```

`ringpane serve` says that it is listening and then keeps running. Leave that window open.

`tailscale serve` is only reachable from your own network. Do not use `tailscale funnel`, because that puts it on the internet. You do not need to open a port in your router.

To start the service when you log in, stop the one in that window first. Then save this as `~/Library/LaunchAgents/ringpane.plist`, with your own paths, and run `launchctl bootstrap gui/$UID ~/Library/LaunchAgents/ringpane.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>ringpane</string>
  <key>ProgramArguments</key><array><string>/usr/bin/python3</string><string>/Users/YOU/ringpane/mac/ringpane</string><string>serve</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
</dict></plist>
```

## 7. The app

Create `ios/App/Local.xcconfig`. Git ignores it.

```
DEVELOPMENT_TEAM = ABCDE12345
PRODUCT_BUNDLE_IDENTIFIER = com.yoursite.ringpane
```

You find your team in Xcode under Settings, Accounts. Open `ios/Ringpane.xcodeproj`, choose your iPhone and press Run. The iPhone has to be in [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device).

Then pair. Run `ringpane pair` on the Mac, in a normal terminal window. In the app you type the address and the code. The address is in `tailscale serve status`, like `mac.yourname.ts.net:8443`.

## If it does not work

| What you see | What it usually is |
|---|---|
| The agent picks up but does not hear you | The echo problem from step 2. `ringpane check` shows whether both halves of the driver are there |
| "RingpaneLine did not start" or "the line did not open" | RingpaneLine may not use the microphone: System Settings, Privacy & Security, Microphone |
| Connected, but no sound either way | The firewall of macOS may block RingpaneLine: System Settings, Network, Firewall, Options |
| "did not pick up" | Type `/voice call` in the session yourself. Claude Code then says what is wrong, for example that the terminal may not use the microphone |
| "there is still text in the input field" | That session has a half-written message. Send it or clear it |
| "there is more than one Claude session" | Two sessions run in the same tmux session, in panes or windows |
| "Your Mac cannot be reached" | Tailscale is off on one of the two, or `ringpane serve` is not running |
| The sound of the Mac stays quiet after a crash | `ringpane hangup` closes everything and restores the devices |

`~/.local/state/ringpane/log.ndjson` has a line for everything that happened. It never holds what was said, a key or a code.
