# Agent No Sleep

A macOS menu bar app that keeps your Mac awake, even with the lid closed, so AI agents can keep working. The Mac only sleeps when you choose **Sleep Now**.

<img src="docs/menu.png" alt="Agent No Sleep menu: Never sleeping, even with the lid closed. Sleep Now, Never Sleep, Dim Screen When Lid Closes, Open at Login, Uninstall, Quit." width="400">

## The problem

I wanted a menu bar app that was a hard "never allow my laptop to sleep" switch plus a "go to sleep now" button:

> I have an idea to make Sleep Bar be the "never allow my laptop to sleep / disable sleep" and "go to sleep now" menu bar. I want this to be hardcore for lid closers. I generally want it to be "NEVER SLEEP" unless I sleep it manually from the app.

Existing tools (Amphetamine, Caffeine, `caffeinate`) stop *idle* sleep, but closing the lid still sleeps the Mac unless you plug in an external display. That kills anything running on it: agents, long builds, remote sessions.

macOS does have a real "never sleep" switch, `sudo pmset disablesleep 1`, and it does survive a closed lid. But it's all or nothing:

- **It breaks sleeping on purpose.** Apple menu > Sleep stops working. There's no way to say "never sleep, except when I tell you to" without going back to the terminal and running `sudo pmset disablesleep 0`.
- **It doesn't handle the screen.** Close the lid and the display stays lit under it, burning battery and heat, because nothing dims or turns it off.
- **It's a hidden terminal command.** Most people who'd want this don't know it exists.

Agent No Sleep wraps that switch in a menu bar app: never sleep is the default, **Sleep Now** actually sleeps the Mac and turns never-sleep back on when it wakes, and the screen dims when the lid closes.

Then the second half of the problem showed up:

> I don't want to lock the Mac. What if I want an agent to control it behind the scenes?

The obvious fix for a lit screen under a closed lid is to turn the display off. But on macOS, display sleep triggers the lock screen and blacks out screen capture. An agent driving the Mac remotely (screen sharing, computer use, clicking through a popup or a captcha) then sees a black screen or a login prompt. So the Mac has to stay awake **and** unlocked with the lid closed.

## What it does

- **Never sleeps by default.** On first launch it asks for your password once and turns on `pmset disablesleep`, which keeps the Mac awake even with the lid closed.
- **Sleep Now** from the menu bar lets the Mac sleep, then turns never-sleep back on when it wakes.
- **Dims instead of locks.** When the lid closes it sets the built-in screen's brightness to 0. When the lid opens it restores your brightness. No display sleep, so no lock screen, and screen capture keeps working for agents.
- **Open at Login**, plus **Uninstall** to restore normal macOS sleep and remove the helper.

Menu bar icon: a sun means the Mac is being kept awake; a moon means it sleeps normally.

## Build and install

Requires macOS 13+ on Apple silicon and the Xcode command line tools.

```sh
./build.sh
cp -R "build/Agent No Sleep.app" /Applications/
open "/Applications/Agent No Sleep.app"
```

## How it works

- `Sources/main.swift`: the whole app (a menu bar item, the lid watcher, the brightness control).
- `Resources/install.sh` installs `Resources/sleepbar-ctl` as a root-owned helper in `/Library/PrivilegedHelperTools/` and adds a sudoers rule that lets your user run only that helper. The helper can do exactly two things: `pmset disablesleep 1` and `pmset disablesleep 0`.
- `Resources/uninstall.sh` turns sleep back on and removes the helper and the sudoers rule.
- The lid state is read from `AppleClamshellState` every 2 seconds (no special permissions needed).

## Caveats

- **Dimming uses a private Apple API** (`DisplayServices`, the same one the brightness keys use). Many brightness utilities rely on it, but a macOS update could break it. If it does, dimming stops working; never-sleep is unaffected.
- **Heat.** A closed laptop running agents in a bag can get hot. macOS still protects itself at critical temperatures, but don't pack it away while it's working hard.
- **Battery.** Never-sleep on battery will drain it. Use Sleep Now when you're done.
- If your menu bar is crowded, the icon can end up hidden behind the notch. Hold ⌘ and drag it somewhere visible, or quit a few other menu bar apps.
