<img align="right" src="docs/icon.png" width="112" alt="Agent No Sleep">

# Agent No Sleep

Close your MacBook and let your agent finish the job. When you want the Mac to sleep, pick Sleep Now from the menu bar.

[Mac downloads](https://github.com/mvanhorn/agent-no-sleep/releases) · [Command line](#command-line) · [Build from source](#build-from-source) · [MIT license](LICENSE)

<img src="docs/menu.png" width="315" alt="The crossed-out moon opens a menu with Sleep Now, Never Sleep, Dim Screen When Lid Closes, Open at Login, Uninstall and Quit.">

## Install

Requires an Apple silicon Mac running macOS 13 or later. Unzip the app, move it to Applications, and open it. Choose Turn On and approve the macOS administrator prompt. The app starts at login unless you uncheck Open at Login.

Never Sleep affects the whole Mac, even on battery. Keep it on a [well-ventilated surface](https://support.apple.com/en-us/102336). Before putting it in a bag, choose Sleep Now and check that it went to sleep. Running jobs can drain the battery and heat up a closed laptop.

## Updates

Version 2.3 adds [Sparkle](https://sparkle-project.org/). If you're running 2.2.1 or earlier, quit the app, replace it in Applications with the first published 2.3 or later release, and reopen it. Your preferences and power permission carry over.

Choose **Check for Updates…** in the menu bar to check immediately. Under **Automatic Updates**, choose **Check Only** (the default, once a day), **Download and Install** to let Sparkle handle installation, or **Off** for manual checks. Updates include the bundled command line tool. Check that your agent can tolerate a restart of the menu app before installing. Quitting briefly restores normal sleep.

## Automatic sleep (optional)

Select **Until Agents Finish** to hold the Mac awake during supported work. The menu lists active agents and releases the hold one minute after the last one finishes. Under **Sleep Options**, adjust the grace period or set a maximum duration, require external power or enable thermal protection. Limits are off by default and require the menu app to stay running.

T3 Code desktop uses its own keep-awake signal. Codex, Claude Code and Antigravity require hook configuration. See [setup, limits and recovery](docs/automatic-sleep.md) before closing your Mac. Releasing the hold allows normal sleep. If you have disabled idle sleep or another app keeps your Mac awake, an open Mac may stay awake.

Thanks to [@misterburton](https://github.com/misterburton) for contributing Until Agents Finish, agent hooks and sleep limits in [PR #3](https://github.com/mvanhorn/agent-no-sleep/pull/3).

## Command line

Version 2.2 includes `agent-no-sleep`. With the app in Applications, link the command into a directory on your PATH. The link follows app updates.

```sh
mkdir -p "$HOME/.local/bin"
ln -s "/Applications/Agent No Sleep.app/Contents/MacOS/agent-no-sleep" "$HOME/.local/bin/agent-no-sleep"
export PATH="$HOME/.local/bin:$PATH"
agent-no-sleep status --json
```

If `configured` is false, run `agent-no-sleep setup` once from an administrator account, or use Set Up in the menu to authorize a standard account. Run the command as yourself. Only setup and permission removal can prompt for a password. Terminal setup installs the permission without changing the current sleep setting or adding a login item.

```sh
agent-no-sleep on          # Keep the Mac awake with the lid closed
agent-no-sleep status      # Read the actual system setting
agent-no-sleep dim off     # Stop dimming on lid close
agent-no-sleep dim on      # Restore lid dimming
agent-no-sleep off         # Allow normal sleep
```

`agent-no-sleep sleep` asks the Mac to sleep immediately. This can interrupt SSH. The menu app restores your saved choice when the Mac wakes. Without the app running, use `agent-no-sleep on` again after wake. The CLI works over SSH, but only the running menu app watches the lid and changes brightness.

Use `--json` for scripts. For example, `agent-no-sleep status --json` can return `{"configured":true,"dimWhenClosed":true,"sleepDisabled":false}`. Here the account has the permission installed and the Mac can sleep. Errors go to stderr. Exit codes are 0 for success, 64 for invalid arguments, 77 for permission problems and 1 for other failures. JSON mode never prompts.

For a CLI-only install, `agent-no-sleep remove-permission` restores normal sleep and removes the current account's rule. If you also enabled Open at Login, use Uninstall in the app to remove the login item. Remove the link with `rm "$HOME/.local/bin/agent-no-sleep"`.

## Why I built it

I wanted to start an agent, close the lid, and come back to finished work. Keeping the Mac awake while it's idle only solves half the problem. Close the lid and the agent can still stall.

The Terminal command `sudo pmset -a disablesleep 1` keeps the Mac awake with the lid closed. The catch is that it also gets in the way when you actually want to sleep the Mac. Sleep Now lifts that restriction, asks macOS to sleep, then restores Never Sleep when the Mac wakes.

## Using the menu

- After choosing Sleep Now, lift your hand from the trackpad. The app waits for 1.5 seconds of quiet input. A new click, keystroke or scroll cancels the request. If the display wakes immediately, the app can retry once. It stops if input stays active for seven seconds.
- The crossed-out moon means sleep prevention is active. Uncheck the selected mode to allow normal sleep again. The icon changes to Zzz.
- Dim Screen When Lid Closes saves the built-in display brightness, sets it to zero, and restores it when you open the lid. This lets a screen-sharing agent keep working without the app requesting display sleep.
- Dimming does not lock the Mac. Your [macOS lock settings](https://support.apple.com/guide/mac-help/mchlp2270/mac) still apply. The app cannot unlock a session or guarantee that screen capture stays available.
- Quit restores normal sleep. Reopening the app reapplies your manual choice. Quitting ends automatic mode.
- Uninstall restores normal sleep, removes the permission and login item, and quits. You can then move the app to the Trash.

If the icon is hidden behind the notch, hold Command and drag another menu bar item out of the way.

## What the admin prompt allows

[Power.swift](Sources/Power.swift) installs a root-owned rule in `/private/etc/sudoers.d/agent-no-sleep-<uid>`. Any process running as your account can then run exactly these two commands as root without a password under this rule.

```sh
/usr/bin/pmset -a disablesleep 1
/usr/bin/pmset -a disablesleep 0
```

The app checks the lid locally once a second. Sparkle contacts GitHub for the signed update feed and verifies the update archive before extraction. Upgrading from Sleep Bar removes its old helper and rule during setup. Dimming relies on Apple's private DisplayServices framework and may stop working after a macOS update.

### Recovery

The sleep setting can survive a crash or a force quit. If the app is gone, run `sudo /usr/bin/pmset -a disablesleep 0` in Terminal to allow normal sleep. Press the brightness-up key if the display is still dark. To remove this version's permission without the app, run `sudo /bin/rm -f "/private/etc/sudoers.d/agent-no-sleep-$(id -u)"` from the account that installed it.

## Build from source

Install the Xcode command line tools, then run the following in the repository.

```sh
./build.sh
ditto "build/Agent No Sleep.app" "/Applications/Agent No Sleep.app"
open "/Applications/Agent No Sleep.app"
```

The first build downloads a pinned Sparkle archive and verifies its SHA-256 checksum. Local builds use an ad hoc signature. Run `Tests/test.sh` to check the app bundle, sleep status parsing and authorization scripts without changing power settings. A disposable test app checks a signed feed over loopback with a temporary key. GitHub Actions also exercises the switch and captures the menu on a disposable Mac.

## Publishing updates

1. Increment `CFBundleVersion` in `build.sh` for every release. Keep the short version and CLI version in sync. Run `Tests/test.sh` before signing.
2. Set `SIGN_IDENTITY` to the Developer ID Application identity and run `./build.sh`. Submit the zipped app for Apple notarization and staple the accepted ticket to `build/Agent No Sleep.app`.
3. Run `./release.sh` on the signing Mac. It checks the notarization and the Sparkle Keychain account `dev.sleepbar.app`, then creates and verifies the ZIP and signed feed in a fresh build directory. Keep a secure backup of the Sparkle private key outside this repository. The public key in `build.sh` must match it.
4. Attach the generated ZIP, `appcast.xml`, and `SHA256SUMS` to a draft GitHub release tagged `v<short version>`. Publish it as the latest stable release with all three files together. Each stable release must include the feed because clients use `releases/latest/download/appcast.xml`. Verify the hosted files against the generated checksums. Editing either signed file requires regenerating the feed.
