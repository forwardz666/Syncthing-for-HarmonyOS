/**
 * App-wide constants: preference keys, run-condition values, and the few
 * path/file names the app itself relies on.
 *
 * Only members that are actually referenced are kept here. The Android-port
 * leftovers (config.xml/cert.pem/index-v2 paths, per-folder preference key
 * builders, proxy/Tor/backup keys, ...) were removed because the embedded Go
 * core owns those files and no ArkTS code read them.
 */
export class Constants {
  static readonly FILENAME_STFOLDER: string = '.stfolder';

  // ——— Run conditions ———
  static readonly PREF_RUN_ON_MOBILE_DATA: string = 'run_on_mobile_data';
  static readonly PREF_RUN_ON_ROAMING: string = 'run_on_roaming';
  static readonly PREF_RUN_ON_WIFI: string = 'run_on_wifi';
  static readonly PREF_RUN_ON_METERED_WIFI: string = 'run_on_metered_wifi';
  static readonly PREF_USE_WIFI_SSID_WHITELIST: string = 'use_wifi_whitelist';
  static readonly PREF_WIFI_SSID_WHITELIST: string = 'wifi_ssid_whitelist';
  static readonly PREF_POWER_SOURCE: string = 'power_source';

  static readonly POWER_SOURCE_CHARGER_BATTERY: string = 'ac_and_battery_power';
  static readonly POWER_SOURCE_CHARGER: string = 'ac_power';
  static readonly POWER_SOURCE_BATTERY: string = 'battery_power';

  static readonly PREF_RESPECT_BATTERY_SAVING: string = 'respect_battery_saving';
  static readonly PREF_RESPECT_MASTER_SYNC: string = 'respect_master_sync';
  static readonly PREF_RUN_IN_FLIGHT_MODE: string = 'run_in_flight_mode';
  static readonly PREF_RUN_ON_TIME_SCHEDULE: string = 'run_on_time_schedule';
  static readonly PREF_SYNC_DURATION_MINUTES: string = 'sync_duration_minutes';
  static readonly PREF_SLEEP_INTERVAL_MINUTES: string = 'sleep_interval_minutes';

  // ——— App preferences ———
  static readonly PREF_APP_THEME: string = 'app_theme';
  static readonly PREF_START_SERVICE_ON_BOOT: string = 'always_run_in_background';
  static readonly PREF_EXIT_REQUESTED: string = 'exit_requested';
  // Latest system suspend reason/message, kept for diagnostics.
  static readonly PREF_BACKGROUND_SUSPEND_REASON: string = 'background_suspend_reason';
  static readonly PREF_BACKGROUND_SUSPEND_MESSAGE: string = 'background_suspend_message';

  static readonly PREF_WEBUI_API_KEY: string = 'webui_api_key';
  // No DEFAULT_WEBUI_API_KEY: the key is generated per install
  // (Utils.generateApiKey) and persisted. A shared constant would let any local
  // process control the core.

  static readonly PREF_VERBOSE_LOG: string = 'verbose_log';
  // i18n: app language preference ('system' | 'zh-CN' | 'en-US').
  static readonly PREF_APP_LANGUAGE: string = 'app_language';
  static readonly PREF_APP_LANGUAGE_SYSTEM: string = 'system';

  // Persisted FOLDER-picker grant (public-directory sync fallback).
  static readonly PREF_WORK_FOLDER_URI: string = 'work_folder_uri';
  static readonly PREF_WORK_FOLDER_PATH: string = 'work_folder_path';
  static readonly PREF_HAS_REQUESTED_DOWNLOAD_PERM: string = 'has_requested_download_perm';

  // Unified sync container: <Download|selected root>/Syncthing/<folderId>.
  static readonly UNIFIED_SYNC_SUBDIR: string = 'Syncthing';
  static readonly UNIFIED_SYNC_FOLDER_ID: string = 'sync-public-download';

  static readonly PREF_LOCAL_DEVICE_ID: string = 'localDeviceID';

  // ——— Force start/stop button state ———
  static readonly PREF_BTNSTATE_FORCE_START_STOP: string = 'btnStateForceStartStop';
  static readonly BTNSTATE_NO_FORCE_START_STOP: number = 0;
  static readonly BTNSTATE_FORCE_START: number = 1;
  static readonly BTNSTATE_FORCE_STOP: number = 2;

  static readonly PREF_EVENT_PROCESSOR_LAST_SYNC_ID: string = 'last_sync_id';

  // ——— Core version ———
  // The bundled Go core is built from syncthing v1.30.0-rc.1.0.20260424131818
  // (verified from the build info embedded in libsyncthingnative.a). It is
  // compiled without the -X version ldflags, so /rest/system/version can report
  // "unknown-dev"; this is the source-verified fallback shown in the UI.
  static readonly SYNCTHING_CORE_FALLBACK_VERSION: string = 'v1.30.0-rc.1';

  // ——— Local REST endpoint ———
  static readonly SYNCTHING_BASE_URL: string = 'http://127.0.0.1:8384';
  static readonly REST_UPDATE_INTERVAL_MS: number = 3000;
  static readonly LOG_FILE_SYNCTHING: string = 'syncthing.log';

  static readonly PREFERENCES_STORE_NAME: string = 'syncthing_preferences';

  static getSyncthingLogFilePath(appFilesDir: string): string {
    return `${appFilesDir}/${Constants.LOG_FILE_SYNCTHING}`;
  }
}
