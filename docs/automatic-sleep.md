# Until Agents Finish

Choose **Until Agents Finish** in the menu before starting a job. This selects automatic mode in place of manual Never Sleep. Wait for the crossed-out moon and check the agent name before closing the lid. An open, idle app alone should never keep the Mac awake.

Each supported job registers separately. After the last one finishes, the app waits for the grace period, restores normal sleep and listens for the next job. New work cancels the countdown. Other apps can still prevent idle sleep. With the lid closed the Mac may sleep immediately when protection ends.

Choose **Until Agents Finish** again to stop monitoring. **Never Sleep** selects manual mode. The CLI commands `on` and `off` also leave automatic mode. Hook events cannot cancel a manual hold. **Sleep Now** and **Quit** end automatic mode and discard tracked jobs. Manual Never Sleep keeps its existing wake and relaunch behavior unless a limit applies.

## Connect agents

The app and its bundled CLI must be from the same build. The examples use the full path under /Applications. Merge only the entries you want into existing configuration files. Keep unrelated hooks. The app never installs or edits these files.

| Client | Setup | When it releases |
| --- | --- | --- |
| T3 Code desktop | Enable **Keep awake while agents work** in T3 Settings → Maintenance. No hook needed. | When T3 releases its own hold. T3 0.1.18 includes background tasks, watched checks and its own 60-second delay before this app's grace period. |
| Codex | Merge [these events](hooks/codex.json) into ~/.codex/hooks.json. Review and trust the commands under /hooks or Settings → Hooks. | Stop or Interrupt for that turn. SessionEnd also clears remaining turns in that session. |
| Claude Code | Merge [these events](hooks/claude.json) into ~/.claude/settings.json. Review the commands under /hooks. | Stop with no reported background work, StopFailure, Interrupt or SessionEnd for that session. A Stop that lists in-flight tasks keeps the session active until a later terminal event. |
| Antigravity | Merge [this named hook](hooks/antigravity.json) into ~/.gemini/config/hooks.json. Check the client's Hooks panel. | Stop for that conversation, unless the event explicitly reports that it is still busy. Repeated PreInvocation events count once. |

Start a fresh conversation after configuring hooks. Only local clients sending events to this Mac count. T3 detection recognizes the local T3 Code, T3 Code (Beta) or T3 Code (Nightly) desktop server listed in `~/.t3/userdata/server-runtime.json` and its direct `caffeinate` command. A different T3 home, headless service or a change in T3's implementation could prevent detection. No T3 conversations or databases are opened.

Hooks read event JSON on standard input. The app saves an agent label and hashed identifiers for active jobs. It never writes prompts, responses or transcripts. Each client must actually deliver its hooks. Waiting for approval, a Claude background task without a later stop, an interrupted client, or a missed stop event can leave a job registered. Choose a maximum duration to bound that case while the app runs. If needed, turn automatic mode off to clear all registrations. Restarting the app discards old hook registrations. A running T3 hold can be detected again.

## Sleep Options

- **Grace Period** applies only to automatic mode. Choose no delay, 30 seconds, one minute (default), or five minutes.
- **Maximum Duration** applies to one continuous hold, including the grace period. Choose 30 minutes, one, two, four or eight hours. No limit is the default. Adding jobs does not reset the clock.
- **Only While Plugged In** prevents a hold on battery or when external power cannot be verified.
- **Thermal Protection** releases the hold if macOS reports serious or critical thermal pressure.

The last three options start off and apply to both manual and automatic holds. When a limit ends a hold, the menu shows the reason. Choose a mode again to resume. Cooling or reconnecting power alone will not restart that hold. Leave the menu app running to enforce limits. CLI `on` requires it whenever limits are configured.

**Before packing your Mac, choose Sleep Now and verify it sleeps.** A timer cannot protect the computer while the app is hung or has crashed. The system-wide override can survive a crash. If it does, use `agent-no-sleep off` or see [Recovery](../README.md#recovery). This feature cannot wake a sleeping Mac remotely.

## Integration references

See the [T3 power settings](https://t3.codes/docs/diagnostics), [T3 server implementation](https://github.com/pingdotgg/t3code/blob/main/apps/server/src/background/KeepAwake.ts), [Codex hooks](https://developers.openai.com/codex/hooks/), [Claude Code hooks](https://code.claude.com/docs/en/hooks), [Antigravity hooks](https://antigravity.google/docs/hooks/) and [Apple thermal states](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.enum).
