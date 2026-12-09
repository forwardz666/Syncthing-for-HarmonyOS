/**
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/.
 *
 * Copyright (c) 2026 forwardz666 and contributors.
 * Syncthing for HarmonyOS is an independent port, not affiliated with or
 * endorsed by the Syncthing project.
 */

import { fileShare, fileUri } from '@kit.CoreFileKit';
import { bundleManager } from '@kit.AbilityKit';
import { Logger } from '../common/Logger';
import { PreferencesManager } from '../data/PreferencesManager';
import { Constants } from './Constants';
import { PublicFolderGrant } from './PublicFolderGrant';

const TAG = 'GrantProbe';

const SYSCAP_FOLDER_AUTH = 'SystemCapability.FileManagement.AppFileService.FolderAuthorization';
const SYSCAP_FOLDER_OBTAIN = 'SystemCapability.FileManagement.File.Environment.FolderObtain';
const SYSCAP_FOLDER_SELECT = 'SystemCapability.FileManagement.UserFileService.FolderSelection';

/** One line of the on-screen diagnostic report. */
export interface ProbeRow {
  label: string;
  value: string;
  ok: boolean;
}

export interface ProbeReport {
  rows: ProbeRow[];
  summary: string;
}

/**
 * Silent diagnostic collector for the "re-pick the sync folder on every launch"
 * problem.
 *
 * It reports, without any UI:
 *   - whether the device exposes FolderAuthorization / FolderObtain / FolderSelection
 *   - the stored grant URI/path and whether the path is readable right now
 *   - whether the system considers the grant persistent (checkPersistentPermission)
 *   - whether activatePermission succeeds and the path becomes readable again
 *
 * `EntryAbility` calls `GrantProbe.collect()` at startup so the report is ready
 * when the user opens the diagnostics page; the page can also re-run it.
 */
export class GrantProbe {
  static lastReport: ProbeReport = { rows: [], summary: '' };

  static collect(): void {
    GrantProbe.collectAsync().catch((err: Error) => {
      Logger.w(TAG, `GrantProbe collect failed: ${JSON.stringify(err)}`);
    });
  }

  static async collectAsync(): Promise<ProbeReport> {
    const rows: ProbeRow[] = [];

    rows.push({
      label: 'FolderAuthorization',
      value: GrantProbe.boolText(canIUse(SYSCAP_FOLDER_AUTH)),
      ok: canIUse(SYSCAP_FOLDER_AUTH)
    });
    rows.push({
      label: 'FolderObtain (Download 直连)',
      value: GrantProbe.boolText(canIUse(SYSCAP_FOLDER_OBTAIN)),
      ok: canIUse(SYSCAP_FOLDER_OBTAIN)
    });
    rows.push({
      label: 'FolderSelection (选夹)',
      value: GrantProbe.boolText(canIUse(SYSCAP_FOLDER_SELECT)),
      ok: canIUse(SYSCAP_FOLDER_SELECT)
    });

    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      rows.push({ label: '应用版本', value: `${info.versionName} (${info.name})`, ok: true });
    } catch (err) {
      rows.push({ label: '应用版本', value: `读取失败: ${JSON.stringify(err)}`, ok: false });
    }

    const prefs = PreferencesManager.getInstance();
    const uri = await prefs.getString(Constants.PREF_WORK_FOLDER_URI, '');
    const path = await prefs.getString(Constants.PREF_WORK_FOLDER_PATH, '');
    rows.push({ label: '已保存 URI', value: uri.length > 0 ? uri : '(未选择过目录)', ok: uri.length > 0 });
    rows.push({ label: '已保存路径', value: path.length > 0 ? path : '(无)', ok: path.length > 0 });

    let readableNow = false;
    if (path.length > 0) {
      readableNow = PublicFolderGrant.isPathAccessible(path);
      rows.push({
        label: '该路径现在可读',
        value: GrantProbe.boolText(readableNow),
        ok: readableNow
      });
    }

    if (uri.length > 0 && canIUse(SYSCAP_FOLDER_AUTH)) {
      const readWrite = fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE;

      // 1) Does the system consider the stored grant persistent?
      //    checkPersistentPermission is API 17+; guard with canIUse so lower
      //    runtimes degrade to "unknown" instead of throwing.
      if (canIUse('SystemCapability.FileManagement.AppFileService.FolderAuthorization')) {
        try {
          const states = await fileShare.checkPersistentPermission([
            { uri: uri, operationMode: readWrite } as fileShare.PolicyInfo
          ]);
          const persistent = states.length > 0 && states[0] === true;
          rows.push({ label: '系统认为授权持久', value: JSON.stringify(states), ok: persistent });
        } catch (err) {
          rows.push({ label: '系统认为授权持久', value: `不可用(API17+): ${(err as Error).message}`, ok: true });
        }
      } else {
        rows.push({ label: '系统认为授权持久', value: '设备不支持 FolderAuthorization', ok: false });
      }

      // 2) Wake the persisted grant (documented recovery flow).
      try {
        await fileShare.activatePermission([
          { uri: uri, operationMode: readWrite } as fileShare.PolicyInfo
        ]);
        rows.push({ label: 'activatePermission', value: '成功', ok: true });
      } catch (err) {
        const be = err as Error;
        rows.push({ label: 'activatePermission', value: `失败: ${be.message}`, ok: false });
      }

      if (path.length > 0) {
        const readableAfter = PublicFolderGrant.isPathAccessible(path);
        rows.push({
          label: '激活后路径可读',
          value: GrantProbe.boolText(readableAfter),
          ok: readableAfter
        });
      }

      // 3) URI -> POSIX mapping the app relies on.
      try {
        const mapped = new fileUri.FileUri(uri).path;
        rows.push({
          label: 'URI 转真实路径',
          value: mapped,
          ok: mapped === path
        });
      } catch (err) {
        rows.push({ label: 'URI 转真实路径', value: `失败: ${JSON.stringify(err)}`, ok: false });
      }
    }

    const envRoot = PublicFolderGrant.isEnvironmentRootAvailable();
    rows.push({
      label: 'Download 直连可用',
      value: GrantProbe.boolText(envRoot),
      ok: envRoot
    });
    const container = PublicFolderGrant.getUnifiedSyncPath();
    rows.push({
      label: '统一容器',
      value: container.length > 0 ? container : '(未建立)',
      ok: container.length > 0
    });
    if (path.length > 0) {
      const parent = PublicFolderGrant.parentOfContainer(path);
      rows.push({
        label: '识别出的父目录',
        value: parent,
        ok: parent.length > 0 && parent !== path
      });
    }

    const summary = GrantProbe.buildSummary(rows);
    const report: ProbeReport = { rows, summary };
    GrantProbe.lastReport = report;
    GrantProbe.logReport(report);
    return report;
  }

  /**
   * One-line verdict used both on screen and in hilog, so the outcome is clear
   * without reading the full table.
   */
  private static buildSummary(rows: ProbeRow[]): string {
    const get = (label: string): string => {
      for (let i = 0; i < rows.length; i++) {
        if (rows[i].label === label) {
          return rows[i].value;
        }
      }
      return '';
    };
    if (get('FolderAuthorization') === 'false') {
      return '设备不支持 FolderAuthorization：持久化授权这条路走不通';
    }
    if (get('FolderObtain (Download 直连)') === 'true') {
      return '设备支持 Download 直连：可以改为免选夹方案';
    }
    if (get('已保存路径') === '(无)' || get('已保存路径') === '(未选择过目录)') {
      return '还没有选择过同步目录';
    }
    if (get('该路径现在可读') === 'true') {
      return '授权仍然有效：选择一次后没有失效';
    }
    if (get('系统认为授权持久') === 'false') {
      return '授权未持久化：persistPermission 未成功';
    }
    return '授权已失效：需要重新选择目录';
  }

  private static boolText(value: boolean): string {
    return value ? 'true' : 'false';
  }

  private static logReport(report: ProbeReport): void {
    Logger.i(TAG, '===== GrantProbe report =====');
    for (let i = 0; i < report.rows.length; i++) {
      const row = report.rows[i];
      Logger.i(TAG, `${row.ok ? 'PASS' : 'FAIL'}  ${row.label} = ${row.value}`);
    }
    Logger.i(TAG, `结论: ${report.summary}`);
    Logger.i(TAG, '===== end report =====');
  }
}
