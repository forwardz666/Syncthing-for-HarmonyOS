import { Logger } from '../common/Logger';
import { ServiceLocator, SERVICE_NAMES } from '../common/ServiceLocator';
import { RestApi } from '../network/RestApi';
import { Constants } from '../service/Constants';
import { Device } from '../model/Device';
import { L10n } from '../common/L10n';

const TAG = 'DeviceListPage';

@Component
export struct DeviceListPage {
  @State devices: Device[] = [];
  @State connectedDeviceIds: string[] = [];
  @State isLoading: boolean = true;
  @State showEmpty: boolean = false;
  @State localDeviceId: string = '';

  onWheelSwitch?: (direction: number) => void = undefined;
  private restApi: RestApi | null = null;
  private refreshTimer: number | null = null;
  private listScroller: Scroller = new Scroller();

  aboutToAppear(): void {
    Logger.i(TAG, 'DeviceListPage appearing');
    this.loadDevices(true);
    this.startTimer();
  }

  aboutToDisappear(): void {
    this.stopTimer();
  }

  async loadDevices(showLoading: boolean = false): Promise<void> {
    try {
      if (showLoading) {
        this.isLoading = true;
      }
      const api = ServiceLocator.get<RestApi>(SERVICE_NAMES.REST_API);
      if (api) {
        this.restApi = api;
        await this.loadLocalDeviceId(api);
        const result = await api.getDevices();
        if (result.success && result.data) {
          this.devices = this.filterRemoteDevices(result.data);
          this.showEmpty = this.devices.length === 0;
          await this.loadConnections(api);
        }
      }
    } catch (err) {
      Logger.e(TAG, `Error loading devices: ${JSON.stringify(err)}`);
    } finally {
      if (showLoading) {
        this.isLoading = false;
      }
    }
  }

  private async loadLocalDeviceId(api: RestApi): Promise<void> {
    const result = await api.getSystemStatus();
    if (result.success && result.data !== undefined) {
      if (result.data.myID !== undefined && result.data.myID.length > 0) {
        this.localDeviceId = result.data.myID;
      } else if (result.data.myId !== undefined && result.data.myId.length > 0) {
        this.localDeviceId = result.data.myId;
      }
    }
  }

  private filterRemoteDevices(devices: Device[]): Device[] {
    const rows: Device[] = [];
    for (let i = 0; i < devices.length; i++) {
      const id = this.getDeviceId(devices[i]);
      if (id.length > 0 && id !== this.localDeviceId) {
        rows.push(devices[i]);
      }
    }
    return rows;
  }

  private async loadConnections(api: RestApi): Promise<void> {
    const result = await api.getConnections();
    if (!result.success || result.data === undefined) {
      this.connectedDeviceIds = [];
      return;
    }
    const connected: string[] = [];
    const ids = Object.keys(result.data.connections);
    for (let i = 0; i < ids.length; i++) {
      const id = ids[i];
      if (result.data.connections[id].connected) {
        connected.push(id);
      }
    }
    this.connectedDeviceIds = connected;
  }

  private startTimer(): void {
    this.stopTimer();
    this.refreshTimer = setInterval(() => {
      this.loadDevices(false);
    }, Constants.REST_UPDATE_INTERVAL_MS);
  }

  private stopTimer(): void {
    if (this.refreshTimer !== null) {
      clearInterval(this.refreshTimer);
      this.refreshTimer = null;
    }
  }

  build() {
    Column() {
      Row() {
        Text(L10n.t('app.string.nav_devices'))
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .layoutWeight(1)

        Button(L10n.t('app.string.add'))
          .type(ButtonType.Capsule)
          .height(34)
          .backgroundColor($r('app.color.primary'))
          .fontColor(Color.White)
          .onClick(() => {
            this.getUIContext().getRouter().pushUrl({
              url: 'pages/DeviceDetailPage',
              params: { mode: 'create' }
            });
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 8 })

      if (this.isLoading) {
        Column() {
          LoadingProgress()
            .width(40)
            .height(40)
            .color($r('app.color.primary'))
          Text(L10n.t('app.string.loading_devices'))
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 12 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.showEmpty || this.devices.length === 0) {
        Column({ space: 16 }) {
          Text(L10n.t('app.string.no_devices'))
            .fontSize(18)
            .fontWeight(FontWeight.Bold)

          Text(L10n.t('app.string.add_device_prompt'))
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
            .textAlign(TextAlign.Center)
            .width('80%')

          Button(L10n.t('app.string.add_device'))
            .type(ButtonType.Capsule)
            .backgroundColor($r('app.color.primary'))
            .fontColor(Color.White)
            .onClick(() => {
              this.getUIContext().getRouter().pushUrl({
                url: 'pages/DeviceDetailPage',
                params: { mode: 'create' }
              });
            })
            .margin({ top: 10 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 4, scroller: this.listScroller }) {
          ForEach(this.devices, (device: Device) => {
            ListItem() {
              this.deviceItem(device)
            }
          })
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: 8 })
        .onAxisEvent((event: AxisEvent) => {
          this.handleWheel(event);
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
    .onAxisEvent((event: AxisEvent) => {
      this.handleWheel(event);
    })
  }

  private handleWheel(event: AxisEvent): void {
    // getVerticalAxisValue (API 17) instead of hasAxis (API 22): a zero delta
    // already means no vertical movement, so the axis probe is unnecessary.
    const delta = event.getVerticalAxisValue();
    if (delta === 0) {
      return;
    }
    if (!this.isScrollAtTop()) {
      return;
    }
    const direction = delta > 0 ? 1 : -1;
    if (this.onWheelSwitch !== undefined) {
      this.onWheelSwitch(direction);
    }
  }

  private isScrollAtTop(): boolean {
    try {
      const offset = this.listScroller.currentOffset();
      return offset === undefined || offset.yOffset === undefined || offset.yOffset <= 1;
    } catch (err) {
      return true;
    }
  }

  @Builder
  deviceItem(device: Device) {
    Row() {
      Column({ space: 4 }) {
        Text(device.name || this.getDeviceId(device).substring(0, 8))
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))

        Text(this.getDeviceId(device))
          .fontSize(11)
          .fontFamily('monospace')
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Row({ space: 8 }) {
          Text(this.getConnectionLabel(device))
            .fontSize(11)
            .fontColor(this.getConnectionColor(device))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(4)
            .backgroundColor(this.getConnectionBackground(device))

          Text(device.compression)
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(4)
            .backgroundColor($r('app.color.background_neutral'))
        }
        .margin({ top: 4 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Image($r('sys.media.ohos_ic_public_arrow_right'))
        .width(20)
        .height(20)
        .fillColor($r('app.color.icon_secondary'))
    }
    .width('100%')
    .padding(16)
    .borderRadius(12)
    .backgroundColor($r('app.color.card_background'))
    .onClick(() => {
      this.getUIContext().getRouter().pushUrl({
        url: 'pages/DeviceDetailPage',
        params: { deviceId: this.getDeviceId(device) }
      });
    })
  }

  private getDeviceId(device: Device): string {
    if (device.deviceId !== undefined && device.deviceId.length > 0) {
      return device.deviceId;
    }
    if (device.deviceID !== undefined) {
      return device.deviceID;
    }
    return '';
  }

  private getConnectionLabel(device: Device): string {
    if (device.paused) {
      return L10n.t('app.string.paused');
    }
    return this.isDeviceConnected(device) ? L10n.t('app.string.connected') : L10n.t('app.string.feature_waiting');
  }

  private getConnectionColor(device: Device): ResourceColor {
    if (device.paused) {
      return $r('app.color.warning');
    }
    return this.isDeviceConnected(device) ? $r('app.color.success') : $r('app.color.text_secondary');
  }

  private getConnectionBackground(device: Device): ResourceColor {
    if (device.paused) {
      return $r('app.color.warning_chip_background');
    }
    return this.isDeviceConnected(device) ? $r('app.color.success_chip_background') : $r('app.color.background_secondary');
  }

  private isDeviceConnected(device: Device): boolean {
    const id = this.getDeviceId(device);
    for (let i = 0; i < this.connectedDeviceIds.length; i++) {
      if (this.connectedDeviceIds[i] === id) {
        return true;
      }
    }
    return false;
  }
}
