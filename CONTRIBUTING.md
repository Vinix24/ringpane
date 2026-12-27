# Contributing

Thank you for helping. Open an issue first if your change is bigger than a fix, so you do not build something for nothing.

## Reporting a problem

Say which Mac, macOS, iPhone, iOS and Claude Code version you have (`claude --version`), and what `ringpane check` says. The last lines of `~/.local/state/ringpane/log.ndjson` help too. They never hold what was said, a key or a code, but they do hold the ids of your agents.

Is it a security problem? Then do not open an issue. Use "Report a vulnerability" under the Security tab of this repository.

## Sending a change

- One change per pull request, with a test that fails without it.
- Both test suites have to pass:

```bash
python3 -m unittest discover tests
swift test --package-path ios/Kit
```

- `mac/ringpane` stays one file for Python 3.9 without dependencies, so anyone can read what it does before running it.
- Texts in the app exist in English and Dutch. Do you not speak Dutch? Leave it out and say so in the pull request.

## Rules that do not bend

- Ringpane never types into a session without reading the screen right before, and never types a character that could answer a question from Claude Code.
- Nobody gets a call through without a paired iPhone and an open line.
- No key, pairing code or spoken word ends up in a log.
- No server on the internet and no open port in a router.
