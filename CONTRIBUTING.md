# Contributing to Hermit

Fork the repository, create a branch and open a pull request against `main`. Include the problem, what you changed and how you tested it. For UI changes, include a screenshot using fictional chats. Report security concerns through [the private reporting process](SECURITY.md).

Use macOS 14 or newer with Xcode and Swift 6 or later. Run these checks from the project root.

```sh
swift test
./scripts/build-app.sh
```

The standard tests use disposable chats and simulated Tailscale commands. A local model is optional for testing. See [the README](README.md#development) for the model smoke test.

Keep local chat independent of online services. Describe any new outbound connections in the pull request. Leave private chats, model files, credentials, machine names and unredacted logs out of commits and issues.

Pull requests run read-only checks. Only a maintainer can publish a stable release. For a separately distributed fork, change the bundle identifier, Keychain service, data directory, update URL and Sparkle public key so a fork never receives upstream binaries or opens the same private data by accident.
