# Hermit 🐚

A native Mac app for chatting with local GGUF models. Search encrypted conversations, attach images with a compatible model, and switch models in the message composer. No account or hosted API required.

**Experimental · macOS 14+ · Apple silicon · MIT**

[Download Hermit for Mac](https://github.com/Ryanv030/Hermit/releases/latest/download/Hermit.dmg) · [Release notes and checksums](https://github.com/Ryanv030/Hermit/releases/latest)

![Hermit showing a sample conversation, model picker and chat controls](docs/chat.png)

[Installation](#install-hermit) · [First chat](#get-your-first-reply) · [Use another device](#optional-tailscale-sharing) · [Privacy](#privacy-and-limits) · [Run tests](#development)

## Install Hermit

1. Download **Hermit.dmg** from [GitHub Releases](https://github.com/Ryanv030/Hermit/releases). Open it, drag Hermit to Applications and eject the disk image.
2. Open Hermit from Applications. The app is ad hoc signed and has **no Apple notarization**. macOS may block the first launch because it cannot verify the developer.
3. If that happens, verify that you downloaded the expected release and trust its source. You can compare `shasum -a 256 ~/Downloads/Hermit.dmg` with that release’s `SHA256SUMS`. If you’re sure the app is trustworthy, go to **System Settings → Privacy & Security → Open Anyway** after attempting to launch. The option may be unavailable on managed Macs. [Apple’s instructions](https://support.apple.com/en-us/102445) explain the warning. Stop if the hash differs or macOS reports malware.

## Get your first reply

1. Install [Homebrew](https://brew.sh) if needed. In Terminal, run `brew install llama.cpp`. This supplies the local inference engine.
2. Download a compatible GGUF chat model from a publisher you trust. Start small if memory is limited. If you just installed llama.cpp, click **Check Setup**.
3. Drop the GGUF file into Hermit or choose **Model → Add Model…**. The file stays where it is. To discover a whole collection, use **Add Folder…**.
4. Choose **New Chat** and pick a model in the composer. Click **Load Model** if needed. Once it says **Loaded**, type a question and press Return. Shift-Return adds a line.

Hermit does not host, bundle or update model weights. Model publishers set their own licensing terms.

<details>
<summary>First launch without a model or llama.cpp</summary>

![Setup assistant showing the Homebrew command, Models folder and starter model link](docs/setup.png)

The starter link opens Hugging Face in your browser. After the download finishes, drag the GGUF from Downloads into Hermit.

</details>

### Manage models

**Settings → Library** lists individual files and watched folders. Hermit always looks under `~/Models`. Add other folders, including folders on external drives, to discover new GGUF files in their subfolders automatically. You can also choose **Model → Rescan Models**.

- **Single files** stay in place. Hermit saves the location in local preferences. It won’t add every other model in Downloads.
- **Split models** need all numbered parts together. Select any part or add the folder. Incomplete sets are skipped.
- **Vision models** need their own folder with one matching `mmproj` GGUF. Use **Add Folder…** for that folder. Hermit skips ambiguous projectors.
- **External drives** can be reconnected at the same path. Reconnect the drive before loading a model and unload it before ejecting. If you move or rename a folder, add its new location.
- **Remove from Library** forgets a location. Files stay on disk, and an already loaded model stays in memory until you unload it.

![Model library with a folder on an external drive and an individual download](docs/library.png)

### Chat controls

**Loaded** means the model is in memory. During a reply, **Stop Reply** (⌘.) replaces Send and keeps the model loaded. To free memory, open the model menu in the composer and choose **Unload Model**. Unloading also pauses Tailscale sharing. Choose **Load Model** to start again.

- **Tools → System Prompt** sets instructions for this chat. Try **Add example**, then edit the text. Check **Save as reusable agent** to give those instructions a name.
- **Agent → New Agent** creates a named system prompt. Choose **Save & Use**, then pick the agent in any other chat. **Edit Agents** changes the saved instructions and applies them here. Other chats keep their own copy. **Clear Instructions** resets this chat. Agents only guide replies and have no tools or background tasks.
- **Tools → Compact Chat** becomes available after three replies. The local model summarizes older text, keeping the last two exchanges in full. Future replies use that summary and the messages that follow it. Compaction skips images and thinking traces, and the summary can miss details. **View summary → Use Full History** restores the original context. You can always read, search and export the full conversation.

### Stable updates

Choose **Hermit → Check for Updates…** anytime. To opt into daily checks, open **Settings → Updates**. Checks contact GitHub and its download servers. The [Sparkle](https://sparkle-project.org/) updater verifies the signed feed and download using a public key embedded in the app. This protects subsequent updates. It cannot authenticate your initial download for you.

You decide when to install. Wait for active replies and shared requests to finish before restarting. Updates replace Hermit and leave models and chats in place.

### Troubleshooting

- macOS may ask for Keychain access again after an update. Only grant access to a build you trust. Keep the original key if you need to open previous chats.
- If the model fails to load, open **Privacy** (⌥⌘I) and check the server log. Update llama.cpp with `brew upgrade llama.cpp`. Hermit looks in `/opt/homebrew/bin` and `/usr/local/bin` for `llama-server`.
- If memory is tight, try a smaller model, lower the context to 4K and reduce the conversation cache in **Settings**. New settings start at 8K context and a 1 GB conversation cache. Restart the model to apply changes.
- Thinking modes depend on the model's chat template. Start with **Off**. The **Vision** label in the model menu indicates a detected vision file. It cannot verify compatibility.

## Privacy and limits

**Local inference.** Hermit sends chats to a llama.cpp process on 127.0.0.1. It requests offline mode, disables the built-in web UI and slots page, and uses a random per-start key for the chat API. Some endpoints such as health checks can be public on loopback. Hermit rejects HTTP redirects for chat requests.

**Storage.** Saved agents and chats, including summaries, are encrypted using AES-256-GCM in `~/Library/Application Support/Hermit/Chats`. The key lives in the login Keychain under “Hermit chat key”. Losing it can make the files unreadable. Markdown exports, clipboard contents, model files, preferences, logs and process memory are outside this encryption. Treat them as sensitive.

**Process restrictions.** The [sandbox profile](Sources/Hermit/Sandbox.swift) runs under macOS `sandbox-exec` for the server and watchdog. It restricts outbound IP connections and DNS services. Within your home directory and `/Volumes`, the server gets read access to the selected model files, including numbered parts and the detected vision file. It allows Unix sockets and access to other parts of the filesystem. Only use trusted builds, runtimes and model files.

**Verification.** The Privacy panel samples IP connections every two seconds and can miss short connections. The manual probe attempts one TCP connection to a reserved documentation address with the same profile. Only an explicit permission denial passes. A timeout or unreachable network is inconclusive. This check does not cover every route, process, protocol or macOS version. Hermit has not had an independent security audit.

## Optional Tailscale sharing

Want to use your Mac’s model from a phone or another computer? Hermit can share the model with an **OpenAI-compatible chat app** on your private Tailscale network. Your Mac runs the model. The other device needs Tailscale and a chat app that accepts a custom HTTP Base URL. You don’t need to install Hermit or download the model there.

**Local chat works without Tailscale.** Sharing is off by default. On first setup Hermit starts at port **8484**, skips busy ports and saves the first one that works. Hermit manages [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve) for you. No Terminal commands, router changes or public links are needed for sharing.

### 1. Connect both devices

[Install Tailscale](https://tailscale.com/download) on your Mac and the other device. For personal use, sign in with the same account on both. Connect Tailscale on each device. Check that both appear on the same Tailscale network (called a *tailnet*).

### 2. Share from your Mac

1. Get a reply in Hermit first. Leave the Mac awake and Hermit open.
2. Click **Tailscale** at the bottom of the chat sidebar. You can also press **⌘,** and select **Tailscale** in Settings.
3. Look for **Tailscale connected**. If you just signed in, click **Check Again**. If the model is unloaded, click **Load Model**.
4. Turn on **Share this model over Tailscale**. This restarts the model and can interrupt a reply. Wait for **Sharing your model**.

If your saved Tailscale port is taken, Hermit waits for your choice. Retry your existing port or accept the suggested alternative. You can also pick a specific port under **Advanced**. After switching, copy the new Base URL to your other devices. The API key stays the same.

![Tailscale settings with a sample address, hidden API key, model ID and test link](docs/tailscale.png)

### 3. Connect the other device

First, click **Copy Test Link** on the Mac. Open that link in a browser on the other device while Tailscale is connected. Look for `"status":"ok"` (spacing can vary). This checks that the other device can reach your model. It doesn’t need the API key.

Then choose **OpenAI-compatible** or **Custom provider** in the other device’s chat app. Use the values from **Other device** in Hermit.

| Chat app field | What to paste |
| --- | --- |
| Base URL | The entire **Base URL**, including `http://`, the port and one `/v1`. If the app adds `/v1` itself, omit that suffix. |
| API key | Click **Copy** next to **API key**. Transfer it privately, for example with a password manager. Paste only the key. |
| Model or Model ID | Copy **Model ID** exactly, or select the matching model if the app lists it. |

Send a short message. A reply confirms that the app can reach Hermit and use the key. The Base URL is an API endpoint. Opening it in a browser won’t show a chat page.

### If something goes wrong

| What you see | What to try |
| --- | --- |
| Switch is unavailable | Finish local setup and connect Tailscale. Click **Check Again**. If your network requires device approval, ask its admin. |
| Sharing won’t start | Check that your network allows Serve. Click **Retry**. For a busy saved port, retry or accept the suggested alternative and copy the new Base URL. |
| Test link times out | Check that the Mac is awake, the model is running and both devices are connected. On a managed network, check access to the Mac’s TCP port. If the name won’t resolve, check [MagicDNS](https://tailscale.com/docs/features/magicdns). |
| Test works but chat fails | Use a client that makes requests directly from your device and accepts HTTP over Tailscale. Check for a duplicate `/v1`. For a 401 error, copy the key again. After switching models, update the Model ID. |

### Stop sharing and protect your key

Turn the switch off to stop sharing and restart the local model. Quitting Hermit or unloading the model also ends the session. If you leave the switch on, sharing resumes when the model starts again.

Anyone with network access and the API key can use your Mac’s model. All clients share one key and there are no per-user quotas. Keep the key out of screenshots, logs and public messages. **Advanced → Replace API Key** restarts the model and requires you to update every client. Sharing does not sync your saved chats. The other chat app may keep its own history.

Older builds used persistent Serve rules. Quit the old version normally before upgrading. If a rule remains, inspect `tailscale serve status` and confirm ownership before changing anything.

## Development

Install Xcode with Swift 6 or later. From the source directory, build with the commands below. Swift Package Manager downloads a pinned Sparkle framework on first build. Use `./scripts/build-app.sh --install` to install your own build in `~/Applications` after quitting Hermit.

```sh
swift test
./scripts/build-app.sh
dist/Hermit.app/Contents/MacOS/Hermit --selftest
```

The automated tests run without a model or a Tailscale login. They use temporary files and a fake Tailscale executable. The macOS workflow runs them and checks the app signature on pushes and pull requests.

The optional self-test loads the smallest model in `~/Models` and uses temporary storage and keys. Add `--model-dir PATH` to limit discovery, `--extended` to check compaction, model-specific reasoning and vision responses, or `--tailscale` to **temporarily expose a real test model on tailnet port 48484**. Only use that last flag on a trusted test network. No live sharing is needed for the default checks.

Pull requests are welcome. See [contributing](CONTRIBUTING.md) and [stable releases](docs/releases.md). See [security reporting](SECURITY.md) before sharing logs or reporting a privacy issue.

## Credits and license

Hermit uses [llama.cpp](https://github.com/ggml-org/llama.cpp) as a separate local runtime. [Jan](https://github.com/janhq/jan) inspired the server management approach. Screenshots use sample conversations.

[MIT](LICENSE) covers Hermit. Sparkle and its dependencies have [separate notices](Sparkle-LICENSE.txt). Models and external tools are distributed separately under their own licenses.
