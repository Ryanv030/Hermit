<h1 align="center">
  <img src="docs/icon.png" width="96" height="96" alt=""><br>
  Hermit
</h1>

<p align="center">
  <strong>Your Mac runs the model. Your phone can use it too.</strong>
</p>

<p align="center">
  Hermit is a native Mac app for local AI chat. Drop in a GGUF model and chat offline.<br>
  Search your encrypted history on your Mac, or use the model from a phone over <a href="#optional-tailscale-sharing">Tailscale</a>.
</p>

<p align="center">
  <strong><a href="https://github.com/Ryanv030/Hermit/releases/latest/download/Hermit.dmg">Download Hermit for Mac</a></strong> ·
  <a href="#install-hermit">Setup guide</a> ·
  <a href="https://github.com/Ryanv030/Hermit/releases/latest">Release notes and checksums</a><br>
  Apple silicon · macOS 14+ · Free and open source · Experimental
</p>

![Hermit planning a coastal bike ride, with searchable chats and the model, agent and tools menus beside the message field](docs/chat.png)

## Why Hermit?

- **Chat offline.** Local chat needs no account, subscription or API key. Open the [Privacy panel](#privacy-and-limits) to see the model server’s network activity.
- **Keep your models on an external SSD.** [Add a folder](#manage-models) and switch models in the message field. Hermit reads files in place. Pick a vision model to ask about a screenshot.
- **Save a prompt you keep typing.** Turn your editing instructions into a [reusable agent](#chat-controls). Try it with another model or pick it up in a new conversation.
- **Keep long chats searchable.** Summarize older messages locally, then switch back to the full history whenever you like. Export the entire conversation as Markdown.
- **Run a model that won’t fit on your phone.** Connect a compatible chat app over [Tailscale](#optional-tailscale-sharing). Your Mac does the work. Sharing is off by default.

## Install Hermit

[Download Hermit.dmg](https://github.com/Ryanv030/Hermit/releases/latest/download/Hermit.dmg), drag **Hermit** to Applications, eject the disk image and open the installed app.

> [!IMPORTANT]
> Hermit is ad hoc signed and **has no Apple notarization**. macOS may block the first launch. Verify the download before making an exception. Stop if the checksum differs or macOS reports malware.

<details>
<summary>How to verify the download and open Hermit</summary>

Run this in Terminal and compare the result with the `SHA256SUMS` file for your version on [GitHub Releases](https://github.com/Ryanv030/Hermit/releases).

```sh
shasum -a 256 ~/Downloads/Hermit.dmg
```

If the checksum matches, you trust the source and macOS says it cannot verify the developer, go to **System Settings → Privacy & Security → Open Anyway** after trying to open Hermit. Managed Macs may hide this option. [Apple explains the warning](https://support.apple.com/en-us/102445).

</details>

## Get your first reply

Hermit uses **llama.cpp** to run the **GGUF chat model** you choose. Hermit doesn’t bundle, host or update models.

1. **Install the engine.** With [Homebrew](https://brew.sh) installed, run this in Terminal, then click **Check Setup** in Hermit.

   ```sh
   brew install llama.cpp
   ```

2. **Add a model.** Drag your GGUF file into Hermit. Need one to try? Download [Qwen3 0.6B (640 MB)](https://huggingface.co/Qwen/Qwen3-0.6B-GGUF/blob/main/Qwen3-0.6B-Q8_0.gguf) from Hugging Face and drag it in from Downloads.
3. **Start a chat.** Choose **New Chat** (⌘N), pick the model below the message field and click **Load Model** if needed. When you see **Loaded**, type a question and press Return. Shift-Return adds a line.

<details>
<summary>See the setup screen</summary>

![Hermit showing the llama.cpp install command, Add Model and Add Folder buttons, and a starter model link](docs/setup.png)

</details>

[Model library](#manage-models) · [Chat controls](#chat-controls) · [Tailscale](#optional-tailscale-sharing) · [Privacy](#privacy-and-limits) · [Troubleshooting](#troubleshooting) · [Contributing](#development)

## Using Hermit

### Manage models

Drag in a file or use **Model → Add Model…**. To add an entire collection, choose **Add Folder…**. Hermit watches `~/Models` and any folders you add, including subfolders on external drives. Review locations in **Settings → Library** or refresh with **Model → Rescan Models**.

<details>
<summary>See the library and set up split models, vision models or external drives</summary>

![Hermit’s model library with a folder on an external drive and a single file in Downloads](docs/library.png)

- **Single files** stay in place. Hermit saves the location in local preferences. It won’t add every other model in Downloads.
- **Split models** need all numbered parts together. Select any part or add the folder. Incomplete sets are skipped.
- **Vision models** let you attach images. Put the model and one matching `mmproj` GGUF in their own folder, then use **Add Folder…**. Hermit skips ambiguous projectors.
- **External drives** can be reconnected at the same path. Reconnect the drive before loading a model and unload it before ejecting. If you move or rename a folder, add its new location.
- **Remove from Library** forgets a location. Files stay on disk, and an already loaded model stays in memory until you unload it.

</details>

### Chat controls

**Stop Reply** (⌘.) stops the current response and leaves the model in memory. Choose **Unload Model** from the model menu to free memory and pause Tailscale sharing. Choose **Load Model** to start again.

<details>
<summary>Make a reusable agent from a system prompt</summary>

Choose **Tools → System Prompt**. Use **Add example** or try this editing prompt.

> Keep my voice. Flag the one sentence that’s hardest to follow, explain why and suggest a shorter version. Leave the rest alone.

Choose **Apply to Chat** to use the prompt in this conversation, or check **Save as reusable agent**, name it *Editor* and choose **Save & Use**. Next time, pick **Agent → Editor**.

You can also start with **Agent → New Agent**. **Edit Agents** updates the saved instructions and applies them here. Other chats keep their own copy. **Clear Instructions** resets this chat. Agents are saved prompts. They can’t run tools or background tasks.

</details>

<details>
<summary>Compact a long conversation or restore the full history</summary>

After three replies, choose **Tools → Compact Chat**. Your local model summarizes older text and keeps the last two exchanges in full. Future replies use the summary and the messages that follow it.

Compaction skips images and thinking traces. If the summary misses a detail, choose **View summary → Use Full History**. To save a copy, right-click the chat in the sidebar and choose **Export as Markdown…**.

</details>

## Optional Tailscale sharing

Your Mac can answer messages from another computer or a phone. The other device needs Tailscale and an **OpenAI-compatible chat app** that connects directly to a custom HTTP Base URL. It doesn’t need Hermit or a copy of the model.

**Sharing is off by default.** Turning it on shares access to the running model. Your saved chats stay on your Mac. The other app may keep its own history.

### 1. Connect both devices

[Install Tailscale](https://tailscale.com/download) on both devices. For personal use, sign in with the same account on each. Connect both to the same private network (your *tailnet*). Hermit manages [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve) for you, so you can leave your router settings alone.

### 2. Share from your Mac

1. [Get a local reply](#get-your-first-reply) first. Keep the Mac awake and Hermit open.
2. Click **Tailscale** at the bottom of the sidebar or open **Settings → Tailscale**. Look for **Tailscale connected**. Click **Check Again** if you just signed in.
3. Turn on **Share this model over Tailscale**. This restarts the model, so let any reply finish first. Wait for **Sharing your model**.
4. Click **Copy Test Link** and open the link in a browser on your other device. A response like `{"status":"ok"}` means the device can reach your Mac. This test works without the API key.

![Tailscale settings showing where to copy the Base URL, private API key, Model ID and test link](docs/tailscale.png)

### 3. Connect the other device

In the other chat app, choose **OpenAI-compatible** or **Custom provider**. Copy these values from **Other device** in Hermit.

| Field | What to enter |
| --- | --- |
| Base URL | The full address, including `http://`, the port and one `/v1`. Omit the suffix if the app adds it. |
| API key | Click **Copy** beside the key and transfer it privately, for example through a password manager. |
| Model ID | Paste the exact ID or choose the matching model from the app’s list. |

Send a message. A reply confirms both the connection and the key. Use the test link for browser checks. The Base URL belongs in the chat app.

**Keep the key out of screenshots, logs and messages.** Anyone with network access and the key can use your Mac’s model. All clients share one key without per-user quotas.

<details>
<summary>What if port 8484 is busy?</summary>

On first setup Hermit starts at **8484**, skips busy ports and remembers the first one that works. If that saved port becomes busy later, you can retry it or accept the suggested alternative. You can also pick a port under **Advanced**. After a change, copy the new Base URL to each device. The API key stays the same.

</details>

<details>
<summary>Fix a connection problem</summary>

| What you see | What to try |
| --- | --- |
| Switch is unavailable | Finish local setup and connect Tailscale. Click **Check Again**. If your network requires device approval, ask its admin. |
| Sharing won’t start | Check that your network allows Serve. Click **Retry**. For a busy saved port, retry or accept the suggested alternative and copy the new Base URL. |
| Test link times out | Check that the Mac is awake, the model is running and both devices are connected. On a managed network, check access to the Mac’s TCP port. If the name won’t resolve, check [MagicDNS](https://tailscale.com/docs/features/magicdns). |
| Test works but chat fails | Use a client that makes requests directly from your device and accepts HTTP over Tailscale. Check for a duplicate `/v1`. For a 401 error, copy the key again. After switching models, update the Model ID. |

</details>

### Stop sharing and protect your key

Turn off **Share this model over Tailscale** to stop sharing and restart the local model. Quitting Hermit or unloading the model ends the current session. If the switch stays on, sharing resumes next time the model starts.

If the key leaks, choose **Advanced → Replace API Key**. This restarts the model. Update the key in every client.

<details>
<summary>Upgrading from a version with persistent Serve rules</summary>

Quit the old version normally before upgrading. If a rule remains, inspect `tailscale serve status` and confirm ownership before changing anything.

</details>

## Privacy and limits

Hermit runs [llama.cpp](https://github.com/ggml-org/llama.cpp) on your Mac. You can chat offline after setup. Open **Privacy** (⌥⌘I) to inspect the local server log and sampled network connections.

Saved agents and chats, including summaries, are encrypted using AES-256-GCM in `~/Library/Application Support/Hermit/Chats`. The key lives in the login Keychain under “Hermit chat key”. Losing it can make the files unreadable. Markdown exports, clipboard contents, model files, preferences, logs and process memory are outside this encryption. Treat them as sensitive.

<details>
<summary>How Hermit restricts and checks the local server</summary>

**Local inference.** Hermit sends chats to a llama.cpp process on 127.0.0.1. It requests offline mode, disables the built-in web UI and slots page, and uses a random per-start key for the chat API. Some endpoints such as health checks can be public on loopback. Hermit rejects HTTP redirects for chat requests.

**Process restrictions.** The [sandbox profile](Sources/Hermit/Sandbox.swift) runs under macOS `sandbox-exec` for the server and watchdog. It restricts outbound IP connections and DNS services. Within your home directory and `/Volumes`, the server gets read access to the selected model files, including numbered parts and the detected vision file. It allows Unix sockets and access to other parts of the filesystem. Only use trusted builds, runtimes and model files.

**Verification.** The Privacy panel samples IP connections every two seconds and can miss short connections. The manual probe attempts one TCP connection to a reserved documentation address with the same profile. Only an explicit permission denial passes. A timeout or unreachable network is inconclusive. This check does not cover every route, process, protocol or macOS version. Hermit has not had an independent security audit.

</details>

## Stable updates

Choose **Hermit → Check for Updates…** anytime. To opt into daily checks, open **Settings → Updates**. Checks contact GitHub and its download servers. The [Sparkle](https://sparkle-project.org/) updater verifies the signed feed and download using a public key embedded in the app. This protects subsequent updates. It cannot authenticate your initial download for you.

You decide when to install. Wait for active replies and shared requests to finish before restarting. Updates replace Hermit and leave models and chats in place.

## Troubleshooting

- macOS may ask for Keychain access again after an update. Only grant access to a build you trust. Keep the original key if you need to open previous chats.
- If the model fails to load, open **Privacy** (⌥⌘I) and check the server log. Update llama.cpp with `brew upgrade llama.cpp`. Hermit looks in `/opt/homebrew/bin` and `/usr/local/bin` for `llama-server`.
- If memory is tight, try a smaller model or open **Settings**. Lower the default 8K context to 4K and reduce the 1 GB conversation cache. Restart the model to apply changes.
- Thinking modes depend on the model's chat template. Start with **Off**.
- The **Vision** label in the model menu indicates a detected vision file. It cannot verify compatibility.

## Development

Pull requests are welcome. See the [contributing guide](CONTRIBUTING.md) and [stable release process](docs/releases.md). For privacy issues or sensitive logs, follow the [security reporting guide](SECURITY.md).

Install Xcode with Swift 6 or later. From the project root, run the tests and build the app.

```sh
swift test
python3 scripts/test_versions.py
./scripts/build-app.sh
```

Swift Package Manager downloads a pinned Sparkle framework on the first build. The tests use temporary files and a fake Tailscale executable. They run without a model or Tailscale login. The macOS workflow runs them and checks the app signature on pushes and pull requests.

To install your build in `~/Applications`, quit Hermit and run `./scripts/build-app.sh --install`.

<details>
<summary>Optional self-test with a real model</summary>

```sh
dist/Hermit.app/Contents/MacOS/Hermit --selftest
```

The self-test loads the smallest model in `~/Models` and uses temporary storage and keys. Add `--model-dir PATH` to limit discovery, `--extended` to check compaction, model-specific reasoning and vision responses, or `--tailscale` to **temporarily expose a real test model on tailnet port 48484**. Only use that last flag on a trusted test network. No live sharing is needed for the default checks.

</details>

## Credits and license

[Jan](https://github.com/janhq/jan) inspired Hermit’s approach to managing the llama.cpp server. Screenshots use sample conversations.

[MIT](LICENSE) covers Hermit. Sparkle and its dependencies have [separate notices](Sparkle-LICENSE.txt). Models and external tools are distributed separately under their own licenses.
