![Ringpane: call Claude Code from your iPhone](docs/banner.png)

# Ringpane: call Claude Code from your iPhone

[![License: MIT](https://img.shields.io/badge/license-MIT-fec03a)](LICENSE) ![iOS 18 or newer](https://img.shields.io/badge/iOS-18%2B-1b2f6b) ![macOS 15 or newer](https://img.shields.io/badge/macOS-15%2B-1b2f6b) ![Status: first version](https://img.shields.io/badge/status-first%20version-c8321f) [![Contributions welcome](https://img.shields.io/badge/contributions-welcome-2e7d4f)](CONTRIBUTING.md)

**The native voice call of Claude Code, on your phone.** Tap a name, hear it ring, and talk. The session keeps working on your own Mac, with its own files, tools and history. Halfway through you can say "put me through to the planner", and the other session picks up.

Claude Code can already do the talking: `/voice call` turns a terminal session into a phone call. What was missing is the phone. Ringpane adds a phone book, a ringing tone, transfers, and a private audio line between your iPhone and your Mac.

- **No phone number, no telephony service, no second AI vendor.** The voice is Claude Code's own.
- **Nothing listens on the internet.** Everything goes through your own [Tailscale](https://tailscale.com) network, and the audio is encrypted once more on top of that.
- **It never answers a question for you.** An agent with an open question does not pick up. You answer it on screen first.

> Ringpane is a personal project. It is not affiliated with, endorsed by or supported by Anthropic. `/voice call` is a feature of Claude Code that can change or disappear with any update. Tested with Claude Code 2.1.357.

![The phone book, a call and a transfer](docs/screens.png)

## How it works

![Architecture: the app on your iPhone talks to ringpane serve and RingpaneLine on your own Mac, over Tailscale. Claude Code runs there in tmux.](docs/architecture.svg)

- `mac/ringpane` is one Python file without dependencies. It knows which session belongs to which name, reads the screen before it types, and switches the audio devices.
- `RingpaneLine` is a small Swift program that carries the sound: 24 kHz, in packets of 20 milliseconds, each sealed with ChaCha20-Poly1305 and a key that is new for every line.
- `ios/` is the app, in SwiftUI. It uses the echo cancellation of the iPhone. It is built to keep going with the screen locked and to move from wifi to 5G without a new call.

Background: [why and how I built Ringpane](https://vincentvandeth.nl/blog/claude-code-from-phone-open-source-voice-app), and [the first version with SonoBus](https://vincentvandeth.nl/blog/claude-code-voice-call-iphone-mac), including why macOS filtered the caller out as echo.

## What you need

- A Mac that stays on, with [Homebrew](https://brew.sh), [tmux](https://github.com/tmux/tmux), Python 3.9 or newer and Xcode 26 or newer. I only built it with Xcode 27.0 on macOS 27.0.1.
- An iPhone with iOS 18 or newer. A free Apple account works, but then you have to install the app again every seven days.
- Claude Code, signed in with a claude.ai account. Voice does not work with an API key.
- [Tailscale](https://tailscale.com) on both devices, with [HTTPS certificates](https://tailscale.com/kb/1153/enabling-https) turned on.

## Install

It takes a while the first time, mostly because of the audio drivers. **[docs/setup.md](docs/setup.md)** walks you through it. In short:

```bash
brew install tmux switchaudio-osx blackhole-2ch
git clone https://github.com/Vinix24/ringpane && cd ringpane
scripts/build-driver
scripts/build-line
mkdir -p ~/.config/ringpane
cp docs/config.example.json ~/.config/ringpane/config.json
```

`build-driver` builds the second audio driver and prints how to install it. `build-line` puts RingpaneLine.app in `~/Applications`. Put your own sessions in `config.json`. Then `mac/ringpane check` says which tools, audio devices and settings are still missing, and how to fix that. Start it with:

```bash
/Applications/Tailscale.app/Contents/MacOS/Tailscale serve --bg --https=8443 http://127.0.0.1:10990
mac/ringpane serve
```

Then open `ios/Ringpane.xcodeproj`, put your own team in `ios/App/Local.xcconfig`, run it on your iPhone, and pair it with the code from `mac/ringpane pair`. For transfers by an agent, `ringpane` has to be on your PATH. That is step 5 in the setup.

## Who can be called

Only sessions you name in `~/.config/ringpane/config.json`. A second list, `never`, always wins. Put your servers, client work and private folders there, and nobody can call them, not even when they end up in the phone book by mistake:

```json
{
  "agents": [
    {"id": "writer", "name": "Writer", "tmux": "writer", "cwd": "~/writing", "start": ["tmux", "new-session", "-d", "-s", "writer", "-c", "~/writing", "claude"]},
    {"id": "planner", "name": "Planner", "tmux": "planner"}
  ],
  "never": ["ops", "client-*", "~/Private"]
}
```

## Safety

Whoever is on the line can tell your agent what to do, with everything that agent may do. So:

- **One iPhone, paired with a code** that is shown on the Mac, works once and lasts five minutes. Neither the code nor the key crosses the network. Every request is signed, valid for one minute and accepted once.
- **It reads the screen before it types.** If there is still text in the input field, if somebody typed in the last two seconds, or if a question is open, the call does not go through. On a first call the app says why, in a transfer you hear that it failed. It refuses to type any character that could answer a permission prompt.
- **A spoken yes is not an approval.** Every agent is told so when you call. That is an instruction to a model, not a lock: keep using Claude Code's permission settings for what an agent may do.
- **The microphone does not stay open.** It goes off the moment you hang up. If your iPhone is gone for three minutes, the Mac hangs up and closes the line by itself.
- **Nothing is recorded** by Ringpane. What you say does go to Anthropic, like everything else you tell Claude Code.

What it does not protect you from: somebody with access to your Mac account, or somebody who holds your unlocked iPhone. More in [docs/protocol.md](docs/protocol.md).

## Known issues

This is a first version. It does its job: you call an agent, talk with it, get transferred and hang up. It is not smooth everywhere yet. I tested it on one Mac and one iPhone 15 Pro with iOS 27.

- **The voices can be better.** Claude's own voice in a call could sound better, and `/voice call` has no setting to choose another one. The switchboard uses a macOS voice. The standard ones sound like a robot. The "Enhanced" ones, which you can download for free, are a lot better.
- **Transfers take a moment.** In my test the other agent picked up two to six seconds after the transfer started. Until then you hear a ringing tone. If the agent has to be woken up first, it takes longer and you hear an announcement.
- **The sound is not compressed.** It uses about 180 MB an hour from the iPhone to the Mac, and less the other way.
- **One call at a time,** because Claude Code uses the default audio devices of the Mac. During a call, other sound of the Mac goes to your iPhone too.
- **An agent cannot call you.** That needs push messages and a paid Apple account.
- **An update of Claude Code can break it.** Ringpane finds the call by looking at the screen of Claude Code and at the small file it keeps for every session in `~/.claude/sessions`. If the input field looks different, calls are refused rather than typed blindly. If the call bar looks different, Ringpane says that nobody picked up and hangs up. When you hang up or get transferred, it also asks macOS whether Claude Code still uses the microphone. As long as it does, Ringpane says that it did not hang up, and keeps the microphone of your Mac away from it.
- **Not tested yet:** long calls with the screen locked, moving from wifi to 5G, Bluetooth headsets, CarPlay, and a normal phone call coming in halfway.
- iPhone and macOS only.

## Contributing

Help is welcome, also if you only tell what did not work on your Mac or iPhone. Good places to start are compressing the sound with Opus, faster transfers, an agent that can call you, and a client for Android. [docs/protocol.md](docs/protocol.md) has everything a new client needs. How to send a change is in [CONTRIBUTING.md](CONTRIBUTING.md).

## Tests

```bash
python3 -m unittest discover tests
swift test --package-path ios/Kit
```

The first one is the Mac side and needs no audio, tmux or Claude. The second one is the app and the audio line.

## Credits

[BlackHole](https://github.com/ExistentialAudio/BlackHole) by Existential Audio makes the audio routing possible. It is not included here and has its own license (GPL-3.0). The app uses the typefaces [Fraunces](https://github.com/undercasetype/Fraunces) and [SN Pro](https://github.com/supernotes/sn-pro), both under the SIL Open Font License; the licenses are next to the files.

Ringpane is released under the [MIT license](LICENSE).
