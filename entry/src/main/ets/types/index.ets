/**
 * Types shared by the app's own services.
 *
 * REST payload models live in `ets/model/` (one file per entity). This file only
 * holds the app-level enums/interfaces that are not a 1:1 mirror of the REST
 * contract; the earlier duplicated config interfaces were removed.
 */

export interface RunCondition {
  runOnMobileData: boolean;
  runOnRoaming: boolean;
  runOnWifi: boolean;
  runOnMeteredWifi: boolean;
  useWifiSsidWhitelist: boolean;
  wifiSsidWhitelist: string;
  powerSource: string;
  respectBatterySaving: boolean;
  respectMasterSync: boolean;
  runInFlightMode: boolean;
  runOnTimeSchedule: boolean;
  syncDurationMinutes: number;
  sleepIntervalMinutes: number;
  alwaysRunInBackground: boolean;
}

export type PreferenceValue = string | number | boolean | null;

export class SharedPreferenceEntry {
  key: string = '';
  value: PreferenceValue = null;
}

export type SharedPreferencesData = Array<SharedPreferenceEntry>;

export type ServiceState = 'stopped' | 'starting' | 'active' | 'error';
