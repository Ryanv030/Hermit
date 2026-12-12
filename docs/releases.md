# Publishing a stable Hermit update

## Release day

1. Review and merge the changes intended for this version. Wait for **macOS checks** on `main` and check the model self-test locally.
2. Open **Actions → Publish stable release → Run workflow**. Choose `main`, enter a new version such as `0.1.1` without a leading v, and run it. This publishes a public release.
3. Check the [latest release](https://github.com/Ryanv030/Hermit/releases/latest). It should contain `Hermit.dmg`, `SHA256SUMS` and `appcast.xml`. Open a previous version of Hermit and check for updates. Confirm it offers the new version before installing.

A push, pull request or merge only runs checks. There is no timer or preview channel. The workflow rejects existing releases, older versions and a changed main branch. For a regression, fix or revert the change and publish a higher version. Keep older versions available for manual downloads.

## Signing and access

The official workflow runs on a standard GitHub-hosted Apple silicon Mac. It uses the repository’s `release` environment, restricted to `main`. Only give write access to trusted maintainers. Review changes to workflows, scripts, dependencies and signing settings carefully.

Keep the private Sparkle signing key backed up securely. The matching public verification key is in `scripts/sparkle-public-key.txt`. The `release` environment secret `SPARKLE_PRIVATE_KEY` holds the private signing material in Sparkle’s export format. Import it from a secure location with `gh secret set SPARKLE_PRIVATE_KEY --env release < /path/to/private-export`. Never paste it into a workflow, issue, log or commit.

The signing job verifies the disk image against the public key in the bundle, signs the feed, and publishes both together. The latest release must always include the signed feed. Future updates depend on the original signing key. Losing it may require users to manually reinstall.

Apple Developer ID signing and notarization are separate from these checks. There is no paid Apple signing in this workflow.
