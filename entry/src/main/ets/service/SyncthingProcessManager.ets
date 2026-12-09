import { fileIo } from '@kit.CoreFileKit';
import { Logger } from '../common/Logger';
import { ServiceLocator, SERVICE_NAMES } from '../common/ServiceLocator';
import { RestApi } from '../network/RestApi';
import { Constants } from './Constants';
import { PreferencesManager } from '../data/PreferencesManager';
import { SyncthingNative } from '../native/SyncthingNative';
import { BackgroundDiagnostics } from './BackgroundDiagnostics';
import { Utils } from '../common/Utils';

const TAG = 'SyncthingProcessManager';

export interface ProcessState {
  isRunning: boolean;
  pid: number;
  startTime: number;
}

/**
 * Owns the native bridge boundary to the patched Syncthing Go core.
 *
 * HarmonyOS Next cannot reuse the Android libsyncthingnative.so directly. The
 * core is linked into `libsyncthing_core_bridge.so` at build time; this manager
 * prepares the sandboxed home directory, ensures the local API key exists, and
 * drives the NAPI wrapper that starts the core in-process.
 */
export class SyncthingProcessManager {
  private processState: ProcessState = {
    isRunning: false,
    pid: 0,
    startTime: 0,
  };

  private restApi: RestApi;
  private preferencesManager: PreferencesManager;
  private nativeLibraryDir: string = '';
  private appFilesDir: string = '';
  private apiKey: string = '';

  constructor() {
    this.restApi = new RestApi();
    this.preferencesManager = PreferencesManager.getInstance();
  }

  /**
   * Captures app paths and ensures the local Web GUI API key is available.
   */
  async initialize(nativeLibraryDir: string, appFilesDir: string): Promise<void> {
    const registeredRestApi = ServiceLocator.get<RestApi>(SERVICE_NAMES.REST_API);
    if (registeredRestApi !== undefined) {
      this.restApi = registeredRestApi;
    }
    this.nativeLibraryDir = nativeLibraryDir;
    this.appFilesDir = appFilesDir;
    this.apiKey = await this.ensureApiKey();
    this.restApi.setApiKey(this.apiKey);
    Logger.i(TAG, 'SyncthingProcessManager initialized');
    Logger.d(TAG, `Native lib dir: ${nativeLibraryDir}`);
    Logger.d(TAG, `App files dir: ${appFilesDir}`);
  }

  async startNativeBinary(): Promise<boolean> {
    if (this.processState.isRunning) {
      Logger.w(TAG, 'Native binary already running');
      return true;
    }

    Logger.i(TAG, 'Starting native Syncthing binary');
    BackgroundDiagnostics.record('core.start.request', `home=${this.appFilesDir}`);

    try {
      const logPath = Constants.getSyncthingLogFilePath(this.appFilesDir);
      Logger.i(TAG, `Calling linked Syncthing core home=${this.appFilesDir}, gui=${Constants.SYNCTHING_BASE_URL}`);
      const startResult = SyncthingNative.startSyncthing(
        this.appFilesDir,
        logPath,
        Constants.SYNCTHING_BASE_URL,
        this.apiKey
      );

      if (startResult !== 0 && startResult !== 1) {
        Logger.e(TAG, `Native Syncthing start failed: ${startResult}, ${SyncthingNative.getLastError()}`);
        return false;
      }

      const apiReady = await this.waitForApi(30000);
      if (!apiReady) {
        Logger.e(TAG, `Syncthing REST API did not become available: ${SyncthingNative.getLastError()}`);
        Logger.e(TAG, this.readProcessLogTail());
        return false;
      }

      this.processState.isRunning = true;
      this.processState.pid = 0;
      this.processState.startTime = Date.now();
      Logger.i(TAG, `Native Syncthing started: ${SyncthingNative.getVersion()}`);
      BackgroundDiagnostics.record('core.start.success', `version=${SyncthingNative.getVersion()}`);
      return true;
    } catch (err) {
      Logger.e(TAG, `Failed to start native binary: ${this.formatError(err)}`);
      BackgroundDiagnostics.record('core.start.failed', this.formatError(err));
      return false;
    }
  }

  async stopNativeBinary(): Promise<boolean> {
    if (!this.processState.isRunning) {
      Logger.w(TAG, 'Native binary not running');
      return true;
    }

    Logger.i(TAG, 'Stopping native Syncthing binary');
    BackgroundDiagnostics.record('core.stop.request');

    // 1) Ask the core to shut down gracefully. It closes its SQLite index and
    //    folder state before exiting on its own.
    let graceful = false;
    try {
      const shutdownResult = await this.restApi.shutdown();
      graceful = shutdownResult.success;
      Logger.i(TAG, `REST shutdown requested, success=${graceful}`);
    } catch (err) {
      Logger.w(TAG, `REST shutdown failed: ${JSON.stringify(err)}`);
    }

    // 2) Wait for the REST endpoint to disappear. Only once it is gone has the
    //    core finished writing, so the index cannot be corrupted by a kill.
    const exited = await this.waitForApiDown(15000);

    // 3) Fallback only: the bridge Stop() is used when the core did not exit by
    //    itself. Recorded as a forced stop so diagnostics reveal the failure.
    if (!exited) {
      Logger.w(TAG, 'Syncthing core did not exit gracefully; calling bridge Stop()');
      BackgroundDiagnostics.record('core.stop.forced');
      SyncthingNative.stopSyncthing();
      await this.delay(500);
    }

    this.processState.isRunning = false;
    this.processState.pid = 0;
    BackgroundDiagnostics.record('core.stop.success', `graceful=${graceful}, exited=${exited}`);
    return true;
  }

  private async waitForApiDown(timeoutMs: number): Promise<boolean> {
    const start = Date.now();
    while (Date.now() - start < timeoutMs) {
      if (!await this.isApiAvailable()) {
        return true;
      }
      await this.delay(300);
    }
    return false;
  }

  private delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(resolve, ms);
    });
  }

  isRunning(): boolean {
    return this.processState.isRunning;
  }

  getProcessState(): ProcessState {
    return this.processState;
  }

  async restartNativeBinary(): Promise<boolean> {
    Logger.i(TAG, 'Restarting native Syncthing binary');
    await this.stopNativeBinary();
    return await this.startNativeBinary();
  }

  async isApiAvailable(): Promise<boolean> {
    try {
      const result = await this.restApi.ping();
      return result.success;
    } catch (err) {
      return false;
    }
  }

  async waitForApi(timeoutMs: number = 30000): Promise<boolean> {
    const startTime = Date.now();
    const interval = 500;

    while (Date.now() - startTime < timeoutMs) {
      const available = await this.isApiAvailable();
      if (available) {
        return true;
      }
      await new Promise<void>(resolve => setTimeout(resolve, interval));
    }
    return false;
  }

  /**
   * Returns the persisted local API key, generating and storing a fresh
   * random one on first use.
   *
   * The key gates the Syncthing REST API and Web GUI on 127.0.0.1:8384. It is
   * generated per install and never overwritten, so an existing core config
   * keeps working across restarts. Deliberately no default constant: a shared
   * hardcoded key would let any local process control the core.
   */
  private async ensureApiKey(): Promise<string> {
    const stored = await this.preferencesManager.getString(Constants.PREF_WEBUI_API_KEY, '');
    if (stored.length > 0) {
      Logger.i(TAG, 'Using persisted Syncthing API key');
      return stored;
    }
    const generated = Utils.generateApiKey();
    await this.preferencesManager.putString(Constants.PREF_WEBUI_API_KEY, generated);
    Logger.i(TAG, 'Generated new Syncthing API key');
    return generated;
  }

  private readProcessLogTail(): string {
    const logPath = `${this.appFilesDir}/syncthing-process.log`;
    try {
      const content = fileIo.readTextSync(logPath);
      if (content.length <= 3000) {
        return content;
      }
      return content.substring(content.length - 3000);
    } catch (err) {
      return `No process log available at ${logPath}: ${JSON.stringify(err)}`;
    }
  }

  private formatError(err: Error | Object): string {
    if (err instanceof Error) {
      return `${err.name}: ${err.message}`;
    }
    return `${err}`;
  }
}
