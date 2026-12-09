/**
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/.
 *
 * Copyright (c) 2026 forwardz666 and contributors.
 * Syncthing for HarmonyOS is an independent port, not affiliated with or
 * endorsed by the Syncthing project.
 */

import { pasteboard, deviceInfo } from '@kit.BasicServicesKit';
import { Logger } from '../common/Logger';
import { L10n } from '../common/L10n';
import { ServiceLocator, SERVICE_NAMES } from '../common/ServiceLocator';
import { PreferencesManager } from '../data/PreferencesManager';
import { Constants } from '../service/Constants';
import { BackgroundSyncManager } from '../service/BackgroundSyncManager';
import { GrantProbe, ProbeReport, ProbeRow } from '../service/GrantProbe';

const TAG = 'DiagnosticPage';

/**
 * On-screen diagnostics for the sync-folder grant.
 *
 * The same report is written to hilog by GrantProbe, but this page makes it
 * readable without a device connection: run it after picking a folder, restart
 * the app, and check whether the grant survived.
 */
@Entry
@Component
struct DiagnosticPage {
  @State report: ProbeReport = { rows: [], summary: '' };
  @State isRunning: boolean = true;

  async aboutToAppear(): Promise<void> {
    Logger.i(TAG, 'DiagnosticPage appearing');
    await this.run();
  }

  async run(): Promise<void> {
    this.isRunning = true;
    this.report = await GrantProbe.collectAsync();
    await this.appendAppState();
    this.isRunning = false;
  }

  private boolText(value: boolean): string {
    return value ? 'true' : 'false';
  }

  /**
   * App-state rows that are unrelated to the folder grant but belong in the same
   * report: the background-sync flag is the one users report as "resets itself".
   */
  private async appendAppState(): Promise<void> {
    const prefs = PreferencesManager.getInstance();
    const rows: ProbeRow[] = [];

    const rawBg = await prefs.getBoolean(Constants.PREF_START_SERVICE_ON_BOOT, false);
    rows.push({
      label: '后台同步标志(持久化)',
      value: this.boolText(rawBg),
      ok: true
    });

    rows.push({ label: '设备类型', value: BackgroundSyncManager.deviceType(), ok: true });
    rows.push({
      label: '后台任务模式',
      value: BackgroundSyncManager.getBgModes().join(', '),
      ok: true
    });
    rows.push({
      label: 'TASK_KEEPING 免 ACL',
      value: this.boolText(BackgroundSyncManager.isTaskKeepingDevice()),
      ok: true
    });

    const manager = ServiceLocator.get<BackgroundSyncManager>(SERVICE_NAMES.BACKGROUND_SYNC_MANAGER);
    rows.push({
      label: '后台任务运行中',
      value: manager === undefined ? '(服务未就绪)' : this.boolText(manager.isEnabled()),
      ok: manager !== undefined && manager.isEnabled()
    });
    if (manager !== undefined) {
      const error = manager.getLastError();
      if (error.length > 0) {
        rows.push({ label: '上次错误', value: error, ok: false });
      }
    }

    const conditions = await prefs.getRunConditions();
    rows.push({
      label: '后台同步标志(经读取)',
      value: this.boolText(conditions.alwaysRunInBackground),
      ok: true
    });

    rows.push({
      label: '已保存目录授权标志',
      value: this.boolText(await prefs.getBoolean(Constants.PREF_HAS_REQUESTED_DOWNLOAD_PERM, false)),
      ok: true
    });

    const deviceId = await prefs.getString(Constants.PREF_LOCAL_DEVICE_ID, '');
    rows.push({
      label: '本机设备 ID',
      value: deviceId.length > 0 ? deviceId.substring(0, 16) + '…' : '(未生成)',
      ok: deviceId.length > 0
    });

    this.report = { rows: this.report.rows.concat(rows), summary: this.report.summary };
  }

  private reportText(): string {
    const lines: string[] = [];
    for (let i = 0; i < this.report.rows.length; i++) {
      const row = this.report.rows[i];
      lines.push(`${row.ok ? 'PASS' : 'FAIL'}  ${row.label} = ${row.value}`);
    }
    lines.push(`结论: ${this.report.summary}`);
    return lines.join('\n');
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Button(L10n.t('app.string.back'))
          .width(40)
          .height(40)
          .backgroundColor($r('app.color.button_secondary_background'))
          .fontColor($r('app.color.text_primary'))
          .onClick(() => this.getUIContext().getRouter().back())

        Text(L10n.t('app.string.diagnostics_title'))
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .layoutWeight(1)
          .maxLines(2)
      }
      .width('100%')
      .height(56)
      .padding({ left: 12, right: 12 })

      Text(L10n.t('app.string.diagnostics_desc'))
        .fontSize(12)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ left: 16, right: 16 })

      Row({ space: 8 }) {
        Button(L10n.t('app.string.diagnostics_run'))
          .height(34)
          .fontSize(13)
          .layoutWeight(1)
          .enabled(!this.isRunning)
          .backgroundColor($r('app.color.button_secondary_background'))
          .fontColor($r('app.color.primary'))
          .onClick(() => this.run())

        Button(L10n.t('app.string.diagnostics_copy'))
          .height(34)
          .fontSize(13)
          .layoutWeight(1)
          .enabled(!this.isRunning && this.report.rows.length > 0)
          .backgroundColor($r('app.color.button_secondary_background'))
          .fontColor($r('app.color.primary'))
          .onClick(() => this.copyReport())
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8 })

      if (this.report.summary.length > 0) {
        Text(this.report.summary)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.isAllPass() ? $r('app.color.success') : $r('app.color.warning'))
          .width('100%')
          .padding(12)
          .borderRadius(8)
          .backgroundColor($r('app.color.card_background'))
          .margin({ left: 16, right: 16, top: 8 })
      }

      List({ space: 4 }) {
        ForEach(this.report.rows, (row: ProbeRow) => {
          ListItem() {
            Row() {
              Text(row.ok ? '✓' : '✕')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(row.ok ? $r('app.color.success') : $r('app.color.danger'))
                .width(22)

              Text(row.label)
                .fontSize(13)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(1)

              Text(row.value)
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
                .textAlign(TextAlign.End)
                .layoutWeight(1)
            }
            .width('100%')
            .padding(12)
            .borderRadius(8)
            .backgroundColor($r('app.color.card_background'))
          }
        }, (row: ProbeRow) => row.label)
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 16, right: 16, top: 10 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }

  private isAllPass(): boolean {
    for (let i = 0; i < this.report.rows.length; i++) {
      if (!this.report.rows[i].ok) {
        return false;
      }
    }
    return true;
  }

  private async copyReport(): Promise<void> {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.reportText());
      const systemPasteboard = pasteboard.getSystemPasteboard();
      await systemPasteboard.setData(data);
      this.showToast(L10n.t('app.string.diagnostics_copied'));
    } catch (err) {
      Logger.e(TAG, `Failed to copy report: ${JSON.stringify(err)}`);
    }
  }

  private showToast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message });
    } catch (err) {
      Logger.w(TAG, `showToast failed: ${JSON.stringify(err)}`);
    }
  }
}
