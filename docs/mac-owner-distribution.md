# Owner distribution of Core AI Tools for Mac

This is an owner-only tool. It does not provide public distribution. Two optional LaunchAgents in `Tools/OwnerDistribution` keep `/Applications/Core AI Tools.app` up to date from signed and notarized builds of `oka-yuji/coreai-samples` `main`:

- The **publisher** (`publish.py`) builds a Developer ID release when merged changes reach the app inputs. It uploads the release to a private repository owned by the same owner.
- The **updater** (`update.py`) notices when the app is launched and downloads and verifies a newer release. After you quit the app, it offers **Later** or **Install**.

Neither agent does anything until you run its `setup` command. Without a configuration file, `run` publishes nothing, `tick` does nothing, and `install` changes nothing. `status` only reads. It never creates a configuration. The agents never update themselves. They never stop, kill or unregister Core AI Tools or its integration service. They never touch models, preferences or other user files.

All commands use the system Python 3.9 (`/usr/bin/python3 -I -B`) and the standard library only. Run the setup commands from the repository root. Later commands use the copies that setup installs:

```sh
PUBLISHER="$HOME/Library/Application Support/CoreAIToolsOwnerDistribution/publisher/bin/publish.py"
UPDATER="$HOME/Library/Application Support/CoreAIToolsOwnerDistribution/updater/bin/update.py"
```

| Item | Location |
| --- | --- |
| Configuration and state | `~/Library/Application Support/CoreAIToolsOwnerDistribution/{publisher,updater}/` (`config.json`, `state.json`, mode 600) |
| Agents | `~/Library/LaunchAgents/com.coreai-samples.OwnerDistribution.{Publisher,Updater}.plist` |
| Logs | `~/Library/Logs/CoreAIToolsOwnerDistribution/{publisher,updater}.log` |
| Staged and previous app | `~/Library/Application Support/CoreAIToolsOwnerDistribution/updater/updates.noindex/{staged,previous}/` |
| Build cache | `~/Library/Caches/CoreAIToolsOwnerDistribution/publisher/` |

Logs and command output replace the release repository, its ID, the team ID, the notary profile and the home folder with `[private]` or `~`. Keep these values out of both repositories. You pass them only on the command line during setup.

## Inputs

| Input | Option | How to get it |
| --- | --- | --- |
| Release repository | `--release-repo OWNER/NAME` | A private repository of the source owner. It must not be the source repository. |
| Repository ID | `--release-repo-id ID` | `gh api repos/OWNER/NAME --jq .id` |
| Team ID | `--team-id TEAM` | The 10 characters in parentheses of the Developer ID Application identity in `security find-identity -v -p codesigning` |
| Notary profile | `--notary-profile NAME` | A keychain profile that you create with `xcrun notarytool store-credentials NAME --apple-id APPLE_ID --team-id TEAM`. The command asks for an app-specific password. |
| Baseline source | `--baseline SHA` | The full source commit of the installed build. See below. |
| gh | `--gh PATH` | Optional. The default is `gh` on `PATH`. It must be signed in with read access to the source and write access to the release repository (`gh auth status`). |

The publisher Mac needs Xcode, exactly one `Developer ID Application` identity of the team in the login keychain, the notary profile and the Rust toolchain that `Tools/Irodori/build-inputs.sh` uses. The updater only needs `gh` with read access to the release repository.

## One-time bootstrap

1. Create the private release repository with one unrelated initial commit. Releases are tagged on its own `main`. A source commit is never used as `--target` because it belongs to a different repository.

   ```sh
   gh repo create OWNER/NAME --private --disable-issues --disable-wiki
   git init -b main "$TMPDIR/release-repo-init"
   git -C "$TMPDIR/release-repo-init" commit --allow-empty -m "Initialize releases"
   git -C "$TMPDIR/release-repo-init" push https://github.com/OWNER/NAME.git main
   gh api repos/OWNER/NAME --jq '.id, .private, .owner.login'
   ```

2. Find the baseline source commit. Read the installed build number. Every build of this repository uses the first-parent commit count of its source as `CFBundleVersion`:

   ```sh
   /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "/Applications/Core AI Tools.app/Contents/Info.plist"
   git fetch origin main
   git rev-list --first-parent --reverse origin/main | sed -n "${VERSION}p"
   git rev-list --first-parent --count SHA
   ```

   Replace `VERSION` with the build number, and `SHA` with the printed commit. The last command must print the build number again. If the installed build came from a manual release, use the source commit written in that release instead. Releases whose tags do not match `mac-N` (for example a manual `bootstrap-N` release) are ignored. The baseline is only used until the first managed `mac-N` release exists. After that, the previous release's manifest supplies the source.

## Setup

Publisher (on the Mac that builds):

```sh
/usr/bin/python3 -I -B Tools/OwnerDistribution/publish.py setup \
  --release-repo OWNER/NAME --release-repo-id ID --team-id TEAM \
  --notary-profile NAME --baseline SHA --gh "$(command -v gh)"
```

Updater (on the Mac that uses the app):

```sh
/usr/bin/python3 -I -B Tools/OwnerDistribution/update.py setup \
  --release-repo OWNER/NAME --release-repo-id ID --team-id TEAM --gh "$(command -v gh)"
```

Setup checks the repository ID through the GitHub API. The repository must be private, not archived, owned by the source owner and different from the source. The publisher setup also requires exactly one matching signing identity. Setup then writes `config.json`, copies `contract.py` and the script, writes the agent and loads it. The publisher runs every 1800 seconds and the updater every 60 seconds. You can change these with `--interval`. Add `--no-load` to write the agent without loading it. Load it later with `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.coreai-samples.OwnerDistribution.Updater.plist` (or `.Publisher.plist`).

To change the scripts or the configuration, run `setup` again from an updated checkout. If an agent is already loaded, the new copy runs from its next run. A new interval applies after the next login.

## Validation

```sh
/usr/bin/python3 -I -B -m unittest discover -s Tools/OwnerDistribution -p 'test_*.py' -v
/usr/bin/python3 -I -B "$PUBLISHER" run --dry-run
/usr/bin/python3 -I -B "$PUBLISHER" status
/usr/bin/python3 -I -B "$UPDATER" status
/usr/bin/python3 -I -B "$UPDATER" check
launchctl print gui/$(id -u)/com.coreai-samples.OwnerDistribution.Publisher | grep -E 'state|last exit'
launchctl print gui/$(id -u)/com.coreai-samples.OwnerDistribution.Updater | grep -E 'state|last exit'
tail -n 20 ~/Library/Logs/CoreAIToolsOwnerDistribution/updater.log
```

The unit tests use fake tools in temporary folders. They do not use the network, a GUI, Xcode or launchd. The dry run prints whether `main` would be published, and as which `mac-N`. `update.py status` shows the installed, staged and previous versions, the hold, the last result and the process state. A line such as `processes: app not running; integration service idle (launchctl state: not running)` means the updater can tell whether the app and the service are running. `processes: unknown (...)` means it cannot, and then it installs nothing.

## When a release is made

On each run the publisher:

1. Checks that the configured repository ID is still the approved private repository. It then fetches `main` into a local mirror and requires that GitHub reports the same `main` head.
2. Reads the source of the latest published `mac-N` from its manifest. If no managed release exists yet, it uses the baseline. The source must be on the first-parent history of `main`.
3. Stops without a release when nothing changed in the app inputs: `CoreAISamples/`, `CoreAISamples.xcodeproj/`, `CoreAISamplesKit/` (except `CoreAISamplesKit/Tests/`), `Vendor/`, `Config/Mac/`, `Config/Signing.xcconfig`, `Tools/Irodori/build-inputs.sh` and `project.yml`. Changes to documents, tests or tools only never make a release.
4. Requires a merged pull request for each first-parent commit that changes app inputs (and for the newest commit). The pull request must have `merged_at`, base `main`, the source repository on both the base and the head side (no forks), and a `merge_commit_sha` equal to the commit. There is no manual approval. A commit that changes app inputs without such a pull request stops all later releases. A newest commit without one blocks publishing until a newer qualifying commit becomes the head of `main`.
5. Builds from a clean, detached checkout of the mirror. It uses `-onlyUsePackageVersionsFromResolvedFile` and checks that the packages resolved by Xcode equal `CoreAISamplesKit/Package.resolved`. It signs with Developer ID, notarizes and staples the app, and builds, signs, notarizes and staples `CoreAITools.dmg`. It then verifies the image again before and after mounting it. The version is the first-parent commit count of the source. The manifest `CoreAITools.json` records the tag, version, source repository, source commit, bundle identifier, team and disk image digest.
6. Checks everything again before uploading: the private repository, the provenance of every commit, and that no release of the same or a later version appeared. If `main` moved during the build, the release is abandoned and the next run builds the new head.
7. Creates `mac-N` with the image and the manifest, then checks that the release is published with both assets. Releases are never edited, replaced or deleted.

A failed build is not repeated for the same source until `main` moves or you run `publish.py run --retry` after fixing the cause.

## Launch detection and the prompt

The updater agent runs once at login and then every `--interval` seconds (60 by default). It only looks at processes of your user. It matches their executable path against the app at `/Applications/Core AI Tools.app` and the staged and previous copies. If macOS no longer reports the executable of an unrelated process (for example because its file was deleted or replaced), the updater reads its absolute path with `ps`. If that path is still unclear, the process state counts as unknown and nothing is installed. It reads the integration service state from `launchctl print gui/$(id -u)/com.coreai-samples.DemoApp.LocalTools`. The service counts as running while it has a process, active connections, or a state other than `not running`. Memory use is never treated as a sign of idleness.

- **Launch:** On the first run that sees the app running after it was not running, the updater checks the private repository. It checks at most once every 10 minutes. It downloads only a published `mac-N` that is newer than the installed version and newer than any version you restored away from. It verifies the manifest, the image digest, the signature, Gatekeeper and the stapled ticket before it mounts the image. It then checks the copied app for its version, bundle identifier, team, integration service definition, Gatekeeper and ticket. The running app is not touched.
- **Quit:** On the first run after the app has quit, with an update staged, the updater shows a dialog: "Core AI Tools N is ready." **Later** is the default. If you do not answer within 10 minutes, the dialog closes and counts as **Later**. The dialog therefore appears up to one interval after you quit. A launch and quit that both fall within one interval can go unnoticed. The update is then offered after the next launch and quit. `update.py check` checks right away.
- **Later** keeps the current version. The update is offered again after the next quit.
- **Install** installs at once if both the app and the integration service have exited. Otherwise the installation is queued and the updater keeps waiting. It never stops the service. A service that keeps running after its model has expired therefore delays the installation until it exits. At the latest, this is when you log out. The queued installation stays in the state file and runs at the next login, unless the app or the service is running again by then. In that case it keeps waiting.

The installation is atomic and keeps the same bundle path. The updater first checks the running state and the signature of the installed app. It then removes the execute bits of the installed executable to block new launches, waits two seconds and checks the running state again. Next, it swaps the `Contents` folders with one `renamex_np(RENAME_SWAP)` call. Finally, it checks the new version and that no process started from the old copy. If any check fails, it swaps back and restores the execute bits, and the original app stays usable. A failed swap keeps the update staged. It is offered again after the next quit. The integration service registration is not changed during an update. If a release changes the integration service definition, the updater refuses it. Then you need a manual migration.

## Install, hold and restore

```sh
/usr/bin/python3 -I -B "$UPDATER" install
/usr/bin/python3 -I -B "$UPDATER" hold
/usr/bin/python3 -I -B "$UPDATER" resume
/usr/bin/python3 -I -B "$UPDATER" restore
```

- `install` checks the repository when nothing is staged, then installs now or queues the installation as described above.
- `hold` stops offers and installations and clears a queued decision. Checks still stage releases. `resume` turns offers back on.
- `restore` swaps the kept previous version back in when nothing is running. The version you left is then skipped. Only a later release is offered. The version you left is kept as the previous copy.

An interrupted update is completed or rolled back from the journal in `state.json` on the next run. If `status` reports that the app at the target path needs attention, updates stay stopped. Then quit the app, make sure `launchctl print gui/$(id -u)/com.coreai-samples.DemoApp.LocalTools` shows no process, and copy the kept previous app back:

```sh
ditto "$HOME/Library/Application Support/CoreAIToolsOwnerDistribution/updater/updates.noindex/previous/Core AI Tools.app" "$TMPDIR/Core AI Tools.app"
codesign --verify --deep --strict "$TMPDIR/Core AI Tools.app" && spctl --assess --type execute "$TMPDIR/Core AI Tools.app"
```

Then move the checked copy over `/Applications/Core AI Tools.app` in Finder. Another option is to open a verified `CoreAITools.dmg` from the release repository (`gh release download mac-N --repo OWNER/NAME`). When the app at the target path is the version from before or after the interrupted update again, the next run clears the journal by itself. Do not edit `state.json` by hand.

## Disable and uninstall

To stop an agent without removing it, use `hold` (updater only) or unload the agent:

```sh
launchctl bootout gui/$(id -u)/com.coreai-samples.OwnerDistribution.Updater
launchctl bootout gui/$(id -u)/com.coreai-samples.OwnerDistribution.Publisher
```

These commands only stop the owner distribution agents. Never use `bootout`, `kill` or `disable` on `com.coreai-samples.DemoApp.LocalTools`. Use **Disable Integration** in the app instead. To uninstall, unload the agents and then remove their files:

```sh
rm ~/Library/LaunchAgents/com.coreai-samples.OwnerDistribution.Updater.plist ~/Library/LaunchAgents/com.coreai-samples.OwnerDistribution.Publisher.plist
rm -r "$HOME/Library/Application Support/CoreAIToolsOwnerDistribution" "$HOME/Library/Caches/CoreAIToolsOwnerDistribution" "$HOME/Library/Logs/CoreAIToolsOwnerDistribution"
```

This also removes the kept previous version. The installed app, its models, its settings and the integration registration stay as they are. Published releases stay in the release repository.

## First migration and in-place updates

**In-place update.** The updater replaces one Developer ID build of the team with a newer one at the same path. The bundle identifier, the team, the signing type and the integration service definition stay the same, so the existing registration keeps working. The integration is not disabled and enabled again.

**First migration.** This is the change from a development-signed or ad hoc build to the first Developer ID build. It is done once by hand, because the signing type changes:

1. In the old app, open **Settings → App Integration** and choose **Disable Integration**. Quit the app, and wait until `launchctl print gui/$(id -u)/com.coreai-samples.DemoApp.LocalTools` shows no `pid`.
2. Open the verified `CoreAITools.dmg` of the bootstrap release and replace `/Applications/Core AI Tools.app`. Models and settings stay in place.
3. Open the new app and choose **Enable Integration**. Approve it in **Login Items & Extensions** if macOS asks.

Then compare what the system recorded for the registration with the signature of the installed copy:

```sh
codesign -dv --verbose=2 "/Applications/Core AI Tools.app" 2>&1 | grep -E 'Authority|TeamIdentifier'
sfltool csinfo "/Applications/Core AI Tools.app"
launchctl print gui/$(id -u)/com.coreai-samples.DemoApp.LocalTools | grep -i -E 'program|validation|category|constraint|state'
```

`sfltool csinfo` shows the signing information of the copy at that path now. The `launchctl print` output shows what the registered service was validated with. After the first change of signing type, `launchctl` can still report the old (development) validation category or a launch constraint from the old build. The service then fails to start, or starts from an outdated registration. In that case, open the new copy, choose **Disable Integration** and then **Enable Integration** again. Check that `launchctl print` now reports the Developer ID build. Then verify the real integration as described in [Core AI Tools on Mac](local-tools.md): use a signed client of the same team, check the rejection of an unsupported operation, and run one synthetic request per prepared model. If `launchctl print` reports that the service is not found after the migration, enable the integration in the new copy and check again. Later in-place updates keep this registration.

## Files

- `Tools/OwnerDistribution/contract.py`: shared checks for the configuration, the private repository, manifests, signatures, disk images and agents.
- `Tools/OwnerDistribution/publish.py`: `setup`, `run [--dry-run] [--retry]` and `status`.
- `Tools/OwnerDistribution/update.py`: `setup`, `status`, `check`, `install`, `hold`, `resume`, `restore` and `tick` (the agent run).
- `Tools/OwnerDistribution/test_publish.py` and `test_update.py`: offline tests.
