import { fileIo, picker, fileUri, fileShare, Environment } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Logger } from '../common/Logger';
import { RestApi } from '../network/RestApi';
import { Folder } from '../model/Index';
import { Constants } from './Constants';
import { PreferencesManager } from '../data/PreferencesManager';

const TAG = 'PublicFolderGrant';

/**
 * Result of a FOLDER-picker selection: the `uri` is used for
 * `fileShare.persistPermission` (persistent grant on commercial devices), the
 * `path` is the real POSIX path returned by `FileUri(uri).path`.
 */
export interface FolderChoice {
  uri: string;
  path: string;
}

/** One `persistPermission` attempt: a readable label plus the mode bitmask. */
interface PersistAttempt {
  label: string;
  mode: number;
}

/**
 * Public-directory sync helper (A2, 2026-08-18).
 *
 * Device classes:
 * - Tablet / PC/2in1 / API26+ (`FolderObtain` syscap present):
 *   the unified container lives at `<Download>/Syncthing` and is reached via
 *   `Environment.getUserDownloadDir()` (user_grant READ_WRITE_DOWNLOAD_DIRECTORY,
 *   persistent). No picker needed.
 * - Phone-class devices (e.g. HarmonyOS NEXT phones, API24): the
 *   `FileManagement.File.Environment.FolderObtain` syscap is NOT available
 *   (official docs: `Environment.getUserDownloadDir()` on non-2in1/Tablet
 *   returns error 801 since API26). The only supported way to reach the public
 *   Download dir there is the FOLDER-picker. We fall back to it once: the user
 *   selects the Download (or any) directory, and we keep the SAME container
 *   model `<picked>/Syncthing/<folderId>`.
 * - `fileShare.persistPermission` is attempted for the picked URI (best
 *   effort): on the OpenHarmony generic image it is rejected (13900001,
 *   session-only) and the MainPage dead-folder banner offers a single-tap
 *   re-grant; on commercial HarmonyOS NEXT it may succeed and make re-picking
 *   unnecessary. `fallbackRoot` is re-established from preferences on launch.
 */
export class PublicFolderGrant {
  private static readonly SANDBOX_PREFIX: string = '/data/storage/';

  /**
   * Unified container root on devices without FolderObtain (phone-class).
   * Process-lifetime cache; re-established from Preferences on launch when the
   * persisted grant still holds (see restoreFallbackFromPrefs).
   */
  private static fallbackRoot: string = '';

  static isPublicPath(path: string): boolean {
    if (path === undefined || path === null) {
      return false;
    }
    const p = path.trim();
    if (p.length === 0 || p.indexOf('://') >= 0) {
      return false;
    }
    return !p.startsWith(PublicFolderGrant.SANDBOX_PREFIX);
  }

  static isPathAccessible(path: string): boolean {
    try {
      const entries: string[] = fileIo.listFileSync(path);
      return entries !== undefined && entries !== null;
    } catch (err) {
      return false;
    }
  }

  /**
   * Folders whose configured path is a public (non-sandbox) POSIX path that
   * is no longer readable by this process (grant lost after restart).
   */
  static async findDeadPublicFolders(api: RestApi): Promise<Folder[]> {
    const dead: Folder[] = [];
    if (api === undefined || api === null) {
      return dead;
    }
    const result = await api.getFolders();
    if (!result.success || result.data === undefined) {
      Logger.w(TAG, `findDeadPublicFolders: getFolders failed ${result.error}`);
      return dead;
    }
    const folders: Folder[] = result.data;
    for (let i = 0; i < folders.length; i++) {
      const folder = folders[i];
      if (!PublicFolderGrant.isPublicPath(folder.path)) {
        continue;
      }
      if (!PublicFolderGrant.isPathAccessible(folder.path)) {
        dead.push(folder);
      }
    }
    if (dead.length > 0) {
      Logger.i(TAG, `dead public folders: ${dead.map((f) => `${f.id}@${f.path}`).join(', ')}`);
    }
    return dead;
  }

  /**
   * Select a public directory via the FOLDER picker; returns its real POSIX
   * path plus the uri ('' '' when cancelled / unsupported).
   */
  static async chooseFolder(): Promise<FolderChoice> {
    try {
      if (!canIUse('SystemCapability.FileManagement.UserFileService.FolderSelection')) {
        Logger.w(TAG, 'FolderSelection syscap unavailable');
        return { uri: '', path: '' };
      }
      const docPicker = new picker.DocumentViewPicker();
      const opts = new picker.DocumentSelectOptions();
      opts.selectMode = picker.DocumentSelectMode.FOLDER;
      const uris: string[] = await docPicker.select(opts);
      if (uris === undefined || uris === null || uris.length === 0) {
        return { uri: '', path: '' };
      }
      const uri: string = uris[0];
      const path: string = new fileUri.FileUri(uri).path;
      Logger.i(TAG, `chooseFolder uri=${uri} path=${path}`);
      return { uri: uri, path: path };
    } catch (err) {
      Logger.w(TAG, `chooseFolder failed: ${JSON.stringify(err)}`);
      return { uri: '', path: '' };
    }
  }

  /**
   * Best-effort persistence of a picked directory grant.
   *
   * The official guideline (Core_File_Kit / 授权持久化) uses the minimal
   * `READ_MODE | WRITE_MODE` pair. The previous implementation also requested
   * CREATE/DELETE/RENAME, which are *directory* bits; requesting extra bits
   * risks a whole-policy rejection with 13900001. So the minimal pair is tried
   * first, and only on failure are the extra bits retried.
   *
   * Returns a structured result so the caller can report exactly why a grant
   * did not survive (per-URI reason is carried in `detail`).
   */
  static async persistGrant(uri: string, path: string): Promise<boolean> {
    const preferences: PreferencesManager = PreferencesManager.getInstance();
    const attempts: PersistAttempt[] = [
      { label: 'read+write', mode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE },
      {
        label: 'read+write+create+delete+rename',
        mode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
          | fileShare.OperationMode.CREATE_MODE | fileShare.OperationMode.DELETE_MODE
          | fileShare.OperationMode.RENAME_MODE
      }
    ];

    for (let i = 0; i < attempts.length; i++) {
      const attempt = attempts[i];
      try {
        await fileShare.persistPermission([
          { uri: uri, operationMode: attempt.mode } as fileShare.PolicyInfo
        ]);
        await preferences.putString(Constants.PREF_WORK_FOLDER_URI, uri);
        await preferences.putString(Constants.PREF_WORK_FOLDER_PATH, path);
        Logger.i(TAG, `persistPermission OK (mode=${attempt.label}) uri=${uri}`);
        return true;
      } catch (err) {
        const be = err as BusinessError;
        // 13900001 carries a per-URI PolicyErrorResult[] that says WHICH bit was
        // refused and why. Log it verbatim instead of collapsing to a code.
        Logger.w(TAG, `persistPermission failed (mode=${attempt.label}) code=${be.code} msg=${be.message}`);
        PublicFolderGrant.logPolicyErrorResults(be);
      }
    }
    return false;
  }

  /**
   * Dumps the per-URI failure detail that `persistPermission` attaches to error
   * code 13900001. This is the only way to tell "capability missing" apart from
   * "this specific operation mode is not allowed".
   */
  private static logPolicyErrorResults(err: BusinessError): void {
    const detail = err.data;
    if (detail === undefined || detail === null) {
      Logger.w(TAG, 'persistPermission: no PolicyErrorResult detail attached');
      return;
    }
    try {
      const list = detail as Array<fileShare.PolicyErrorResult>;
      for (let i = 0; i < list.length; i++) {
        const item = list[i];
        Logger.e(TAG, `persistPermission detail[${i}] uri=${item.uri} code=${item.code} reason=${item.message}`);
      }
    } catch (parseErr) {
      Logger.e(TAG, `persistPermission detail(raw)=${JSON.stringify(detail)}`);
    }
  }

  /**
   * Point every dead public folder at `<container>/<folderId>` and rescan.
   * Returns the number of folders recovered.
   */
  static async restoreFoldersToContainer(api: RestApi, dead: Folder[], container: string): Promise<number> {
    if (container.length === 0) {
      return 0;
    }
    let recovered = 0;
    for (let i = 0; i < dead.length; i++) {
      const folder = dead[i];
      folder.path = `${container}/${folder.id}`;
      const put = await api.putFolder(folder.id, folder);
      if (put.success) {
        await api.scanFolder(folder.id).catch(() => undefined);
        Logger.i(TAG, `restored folder ${folder.id} -> ${folder.path}`);
        recovered++;
      } else {
        Logger.w(TAG, `restore folder ${folder.id} failed: ${put.statusCode} ${JSON.stringify(put.error)}`);
      }
    }
    return recovered;
  }

  /**
   * Unified sync container root. On devices with FolderObtain (Tablet/PC,
   * API26+) it is `<Download>/Syncthing` via `Environment.getUserDownloadDir()`.
   * On phone-class devices it is the FOLDER-picker fallback root
   * `<picked>/Syncthing` ('' until the user picks once).
   * Returns '' when neither is available.
   */
  static getUnifiedSyncPath(): string {
    const envRoot = PublicFolderGrant.getEnvironmentRoot();
    if (envRoot.length > 0) {
      return envRoot;
    }
    return PublicFolderGrant.fallbackRoot;
  }

  /**
   * True when the Environment-based (Download) root is available on this
   * device — i.e. Unified-sync needs no picker here.
   */
  static isEnvironmentRootAvailable(): boolean {
    return PublicFolderGrant.getEnvironmentRoot().length > 0;
  }

  private static getEnvironmentRoot(): string {
    try {
      if (!canIUse('SystemCapability.FileManagement.File.Environment.FolderObtain')) {
        return '';
      }
      const downloadPath: string = Environment.getUserDownloadDir();
      if (downloadPath === undefined || downloadPath === null || downloadPath.length === 0) {
        return '';
      }
      return `${downloadPath}/${Constants.UNIFIED_SYNC_SUBDIR}`;
    } catch (err) {
      Logger.w(TAG, `getEnvironmentRoot failed: ${JSON.stringify(err)}`);
      return '';
    }
  }

  /**
   * Path for a specific sync folder inside the unified container.
   */
  static getUnifiedFolderPath(folderId: string): string {
    const root = PublicFolderGrant.getUnifiedSyncPath();
    if (root.length === 0) {
      return '';
    }
    return `${root}/${folderId}`;
  }

  /**
   * Whether the Download-dir permission is currently granted (and the unified
   * container is usable without picker).
   */
  static isUnifiedSyncAvailable(): boolean {
    const path = PublicFolderGrant.getUnifiedSyncPath();
    return path.length > 0;
  }

  /**
   * Re-establish the picker fallback root from a previously persisted grant
   * (Preferences). Returns the container root ('' when none / no longer
   * accessible). Only meaningful on devices without FolderObtain.
   *
   * Two things make this work across restarts:
   *  1. `activatePermission` wakes the persisted URI grant. Without it the
   *     grant can be present in the system database but inactive, which used to
   *     make the app conclude "grant lost" and ask the user to re-pick.
   *  2. The stored path is the PARENT directory; the container is derived with
   *     `containerPath()`. A stored path that already ends in the container name
   *     is normalised, so both shapes work and the container is never doubled.
   */
  static async restoreFallbackFromPrefs(): Promise<string> {
    if (PublicFolderGrant.fallbackRoot.length > 0) {
      return PublicFolderGrant.fallbackRoot;
    }
    if (PublicFolderGrant.isEnvironmentRootAvailable()) {
      return '';
    }
    try {
      const prefs = PreferencesManager.getInstance();
      const storedPath = await prefs.getString(Constants.PREF_WORK_FOLDER_PATH, '');
      const storedUri = await prefs.getString(Constants.PREF_WORK_FOLDER_URI, '');
      if (storedPath.length === 0) {
        return '';
      }

      // Wake the persisted grant first; the documented recovery flow requires
      // activation after a process or device restart.
      await PublicFolderGrant.activateStoredGrant(storedUri);

      const parentPath = PublicFolderGrant.parentOfContainer(storedPath);
      const container = PublicFolderGrant.containerPath(parentPath);
      if (PublicFolderGrant.isPathAccessible(container)) {
        PublicFolderGrant.fallbackRoot = container;
        Logger.i(TAG, `restored container from prefs: ${container}`);
        return container;
      }

      // Legacy/edge case: the stored path might already BE the container.
      if (PublicFolderGrant.isPathAccessible(storedPath)) {
        PublicFolderGrant.fallbackRoot = storedPath;
        Logger.i(TAG, `restored container (already container-shaped): ${storedPath}`);
        return storedPath;
      }

      // Grant really is gone: distinguish "grant lost" from "container missing".
      Logger.w(TAG, `stored container not accessible: ${container}`);
      Logger.w(TAG, `  parent readable = ${PublicFolderGrant.isPathAccessible(parentPath)}`);
      return '';
    } catch (err) {
      Logger.w(TAG, `restoreFallbackFromPrefs failed: ${JSON.stringify(err)}`);
      return '';
    }
  }

  /**
   * Activates a persisted URI grant. Silent no-op when the URI is unknown, the
   * capability is missing, or activation fails — a failure here only means the
   * caller falls back to the picker, it is not fatal.
   */
  private static async activateStoredGrant(uri: string): Promise<boolean> {
    if (uri.length === 0) {
      return false;
    }
    if (!canIUse('SystemCapability.FileManagement.AppFileService.FolderAuthorization')) {
      Logger.w(TAG, 'activateStoredGrant skipped: FolderAuthorization unavailable');
      return false;
    }
    try {
      const mode = fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE;
      await fileShare.activatePermission([{ uri: uri, operationMode: mode } as fileShare.PolicyInfo]);
      Logger.i(TAG, `activatePermission OK for ${uri}`);
      return true;
    } catch (err) {
      const be = err as BusinessError;
      Logger.w(TAG, `activatePermission failed code=${be.code} msg=${be.message}`);
      return false;
    }
  }

  /**
   * Install a freshly FOLDER-picker-granted directory as the unified fallback
   * root.
   *
   * The stored model is: the user picks a PARENT directory (e.g. `Download`) and
   * the container is `<picked>/Syncthing`. The grant is persisted on the picked
   * directory itself, because that is the URI the picker handed out.
   *
   * `pickedPath` may already end with the container name if the user picked the
   * container itself; that case is normalised so the container is never doubled.
   */
  static async setPickerFallback(uri: string, pickedPath: string): Promise<void> {
    if (pickedPath === undefined || pickedPath === null || pickedPath.length === 0) {
      return;
    }
    const parentPath = PublicFolderGrant.parentOfContainer(pickedPath);
    await PublicFolderGrant.persistGrant(uri, parentPath);
    PublicFolderGrant.fallbackRoot = PublicFolderGrant.containerPath(parentPath);
    Logger.i(TAG, `picker fallback set: parent=${parentPath}, root=${PublicFolderGrant.fallbackRoot}`);
  }

  /**
   * Returns `<path>` with a trailing `/Syncthing` removed. Used to normalise a
   * picker result that already points at the container itself.
   */
  static parentOfContainer(path: string): string {
    const normalized = path.endsWith('/') ? path.substring(0, path.length - 1) : path;
    const suffix = `/${Constants.UNIFIED_SYNC_SUBDIR}`;
    if (normalized.endsWith(suffix)) {
      return normalized.substring(0, normalized.length - suffix.length);
    }
    return normalized;
  }

  /**
   * Returns `<parent>/Syncthing`, the container root.
   */
  static containerPath(parentPath: string): string {
    const normalized = parentPath.endsWith('/') ? parentPath.substring(0, parentPath.length - 1) : parentPath;
    return `${normalized}/${Constants.UNIFIED_SYNC_SUBDIR}`;
  }

  /**
   * Ensure the unified container exists and is registered-ready. Resolution
   * order:
   *   1) Environment (Download) root — tablet/PC/API26+ (no picker).
   *   2) Previously persisted picker grant — reused when still accessible.
   *   3) FOLDER-picker — phone-class devices; user picks a public directory
   *      once, then the same container model `<picked>/Syncthing/<folderId>`
   *      applies.
   * Keeps the container as a PLAIN directory (NOT a syncthing folder) and
   * removes the legacy root-folder registration (sync-public-download) so
   * per-subfolder sync folders don't nest inside it.
   * Returns the root path ('' on failure / user cancelled).
   */
  static async ensureUnifiedRoot(api: RestApi): Promise<string> {
    // 1) Environment (Download) — no picker needed.
    if (PublicFolderGrant.isEnvironmentRootAvailable()) {
      const envPath = PublicFolderGrant.getUnifiedSyncPath();
      PublicFolderGrant.fallbackRoot = envPath;
      return await PublicFolderGrant.prepareRoot(api, envPath);
    }
    // 2) Previously persisted picker grant (commercial HarmonyOS).
    const restored = await PublicFolderGrant.restoreFallbackFromPrefs();
    if (restored.length > 0) {
      return await PublicFolderGrant.prepareRoot(api, restored);
    }
    // 3) Fresh FOLDER-picker (phone-class devices).
    const choice = await PublicFolderGrant.chooseFolder();
    if (choice.path.length === 0) {
      Logger.w(TAG, 'unified root unavailable: picker cancelled/unsupported');
      return '';
    }
    await PublicFolderGrant.setPickerFallback(choice.uri, choice.path);
    return await PublicFolderGrant.prepareRoot(api, PublicFolderGrant.fallbackRoot);
  }

  /**
   * mkdir the container (plain dir) + drop the legacy root-folder config, so
   * subfolders stay siblings inside it. Returns the path ('' on failure).
   */
  private static async prepareRoot(api: RestApi, path: string): Promise<string> {
    try {
      if (!PublicFolderGrant.isPathAccessible(path)) {
        fileIo.mkdir(path, true);
        Logger.i(TAG, `mkdir unified container ${path} ok`);
      }
    } catch (err) {
      Logger.w(TAG, `mkdir unified container failed: ${JSON.stringify(err)}`);
      return '';
    }
    // Remove the legacy root-folder registration (old "统一同步文件夹" pointed at
    // this same path) so it doesn't conflict with subfolders. The directory stays.
    try {
      const existing = await api.getFolder(Constants.UNIFIED_SYNC_FOLDER_ID);
      if (existing.success && existing.data !== undefined) {
        await api.deleteFolder(Constants.UNIFIED_SYNC_FOLDER_ID);
        Logger.i(TAG, `removed legacy root-folder registration ${Constants.UNIFIED_SYNC_FOLDER_ID}`);
      }
    } catch (err) {
      Logger.w(TAG, `legacy root cleanup skipped: ${JSON.stringify(err)}`);
    }
    return path;
  }

  /**
   * Ensure a specific subfolder path <Download>/Syncthing/<folderId> exists.
   * Returns the full path ('' on failure).
   */
  static async ensureUnifiedSubdir(folderId: string): Promise<string> {
    const path = PublicFolderGrant.getUnifiedFolderPath(folderId);
    if (path.length === 0) {
      return '';
    }
    try {
      if (!PublicFolderGrant.isPathAccessible(path)) {
        fileIo.mkdir(path, true);
        Logger.i(TAG, `mkdir unified subdir ${path} ok`);
      }
    } catch (err) {
      Logger.w(TAG, `mkdir unified subdir failed: ${JSON.stringify(err)}`);
      return '';
    }
    return path;
  }
}
