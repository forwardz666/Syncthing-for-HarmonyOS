# Changelog

## 2.0.3 - 2026-12-09

### Fixed

- **Sync folder no longer needs re-picking after every launch.** The container path was derived twice (`<picked>/Syncthing` where the stored path could already end in `Syncthing`), so the app concluded the grant was lost. The stored path is now the parent directory, the container is derived once, and both shapes are normalised.
- **The folder grant is now activated on startup** (`fileShare.activatePermission`), matching the documented recovery flow. Previously the persisted grant was never woken.
- **Background sync no longer switches itself off.** Three separate causes: the switch read only the persisted flag while the runtime state was lost on process restart (now restored automatically); a system task cancel could be misclassified as a user removing the notification and clear the preference (now only an explicit user removal clears it); a failed enable rewrote the preference back to `false` (now the preference keeps the user's intent and is retried).
- **Background task mode is chosen by device type.** Phones could not start `taskKeeping` at all (`9800005 Continuous Task verification failed`) because the SDK requires the ACL permission `KEEP_BACKGROUND_RUNNING_SYSTEM` on non-PC/2-in-1 devices. Phones now use `dataTransfer` and publish Live View progress as the system requires; PC/2-in-1 keep `taskKeeping`.
- **Configuration reads are now defensive.** Device fields (`paused`, `compression`, `introducer`, `autoAcceptFolders`, `untrusted`, `name`, `addresses`) only enable a switch when explicitly `true`, so a switch like "暂停设备" no longer appears on after every launch.
- **The local Syncthing API key is generated per install** (256-bit, from the system CryptoArchitectureKit) and persisted. It was previously a hardcoded constant, which let any local process control the core.
- **Stopping the core is now graceful.** `/rest/system/shutdown` is requested and the app waits for the REST endpoint to disappear before clearing state; the bridge `Stop()` is only a fallback when the core does not exit on its own. Killing a core that is still writing its index could corrupt it.
- **The core temp directory is created before use** (`$HOME/tmp` is passed to the core via `TMPDIR` but was never created).
- **Settings saves are serialised.** Rapid toggles used to fire concurrent `PUT /rest/config/options` requests that read a shared stale payload; saves now queue and rebuild the payload from the live UI state.
- **The reported core version is correct** (`v1.30.0-rc.1`, verified from the build info embedded in the static library) and the app version is read from the bundle instead of being hardcoded.
- **`FolderStatus.invalid` is now typed as `string[]`**, matching the upstream REST contract.

### Added

- Added an on-screen diagnostics page (Status → Diagnostics) reporting device capabilities, the persisted folder grant, container resolution and background-task state.
- Added a re-auth entry that reuses the last picked directory instead of starting from scratch.

### Removed

- Removed the unused 22 MB `rawfile/syncthing_core` artifact and its dead installer; the Go core is statically linked into `libsyncthing_core_bridge.so` at build time. HAP size dropped ~43%.
- Removed unreferenced constants, unused REST helpers, a duplicated run-condition path and an empty trust-manager shell.

### Compatibility

- `compatibleSdkVersion` / `targetSdkVersion` remain `6.0.0(20)`, which is the actual minimum required by the APIs in use. `hasAxis` (API 22) was replaced with `getVerticalAxisValue` (API 17) to keep that floor honest.
- Compiler warnings dropped from 21 to 9; the remaining ones are accepted syscap advisories for optional features.

## 2.0.1 - 2026-08-21

### Added

- Added long-running background support on PC/2-in-1 via `taskKeeping` continuous task mode; Syncthing can now stay alive in the background for long periods without being canceled after 10 minutes.
- Added silent start/end notifications (`后台同步已开始` / `后台同步已结束`) so users hear only when background sync starts and stops, not on every progress update.

### Changed

- Switched the continuous-task mode from `dataTransfer`/`multiDeviceConnection` to `taskKeeping` on supported PC/2-in-1 devices to avoid system cancellation caused by missing Live View progress updates (`detailedReason=12`) or missing distributed multi-device business (`detailedReason=10`).
- Stopped publishing Live View progress notifications during sync; progress is still tracked internally and used to refresh the continuous task without repeated ringing.
- Corrected cancel-callback classification: when the detailed cancel reason is available, only `USER_CANCEL_REMOVE_NOTIFICATION` is treated as a user removal; other system cancel reasons now trigger automatic re-enable instead of being mistaken for user cancellation.

### Validated

- Real-device validation on HarmonyOS PC: `taskKeeping` continuous task remained alive beyond the previous 10-minute data-transfer cancel window, with no repeated notification sounds.
- Unsigned HAP built as `Syncthing-for-HarmonyOS-v2.0.1-unsigned.hap`.

## 2.0.2 - 2026-08-22

### Added

- Added Syncthing REST pause/resume wrappers used by run-condition enforcement.
- Added run-condition enforcement in `SyncthingService` so Wi-Fi/mobile data, metered Wi-Fi, power source, battery saver, timed schedule, and force start/stop can pause or resume the embedded Syncthing core instead of stopping the service.
- Added immediate Status page force-mode execution so `Follow`, `Force Start`, and `Force Stop` apply without waiting for the next background interval.
- Replaced the loading/error icon with the app's Syncthing icon instead of the default HarmonyOS icon.
- Added a blue moving indicator under the selected `设备/文件夹/状态` tab; the selected text and indicator now stay in sync during tab animations and swipe/wheel switching.

### Changed

- Enabled the Power Source and Respect Battery Saver controls in Sync Conditions.
- Kept platform-gated run conditions visibly disabled for roaming, SSID whitelist, master sync, and flight mode.
- Unified the app background to the grayish-white `page_background`; removed remaining pure-white top/bottom areas and prevented the bottom area from covering content after opening Settings.
- Aligned the `设备、添加` header row background on the Devices page with the `文件夹、添加` header row on the Folders page (both now use the page background).
- Reworked Settings list sections so each title uses one rounded card containing all options with inner dividers, instead of several independently rounded text boxes stacked together.
- Language selector in Settings now displays the currently selected language value, consistent with the theme selector.
- Renamed `SYNCTHING连接` to `Syncthing连接`.
- Updated README feature status and validation notes for run conditions and continuous background sync.

### Validated

- Built the unsigned HAP with DevEco/Hvigor as `Syncthing-for-HarmonyOS-v2.0.2-unsigned.hap`.
- Installed and started the HAP on a HarmonyOS Next phone.
- Verified the embedded Syncthing REST health endpoint, peer connection status, continuous background task snapshot, and pause/resume behavior through local port forwarding.
- Verified tab animation/indicator sync, settings grouping/language display, and background alignment on device.
