import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FrameSink } from '../mirror/FrameSink';
import { captureOtherPane, currentWindow, describeError, measureOtherPane } from '../mirror/MirrorCapture';
import { defaultFilters, FilterSettings, renderFiltered } from '../mirror/ImageFilters';
import { MirrorSurface } from '../mirror/MirrorSurface';

const DOMAIN = 0x0000;
const FRAME_INTERVAL_MS = 550;

@Entry
@Component
struct Index {
  @State running: boolean = false;
  @State frozen: boolean = false;
  @State hasFrame: boolean = false;
  @State statusText: string = '先与另一个应用组成分屏，再开始镜像。';
  @State sideText: string = '未分屏';
  @State useGray: boolean = true;
  @State useInvert: boolean = false;
  @State useEdge: boolean = false;
  @State useSharpen: boolean = true;
  @State contrastLevel: number = 1.4;
  @State sharpenLevel: number = 0.8;

  private timerId: number = -1;
  private busy: boolean = false;
  private sourceMap: image.PixelMap | null = null;
  private pageVisible: boolean = true;
  private filterDirty: boolean = false;
  private frameSink: FrameSink = new FrameSink();

  aboutToAppear(): void {
    this.refreshPaneStatus();
    const win = currentWindow();
    if (win !== null) {
      win.on('windowSizeChange', () => {
        this.refreshPaneStatus();
      });
      win.on('windowStatusDidChange', () => {
        this.refreshPaneStatus();
      });
    }
  }

  aboutToDisappear(): void {
    this.stopMirror();
    this.releaseSource();
    const win = currentWindow();
    if (win !== null) {
      win.off('windowSizeChange');
      win.off('windowStatusDidChange');
    }
  }

  onPageShow(): void {
    this.pageVisible = true;
    if (this.running) {
      this.scheduleNext(40);
    }
  }

  onPageHide(): void {
    this.pageVisible = false;
    this.clearTimer();
  }

  private settings(): FilterSettings {
    const settings = defaultFilters();
    settings.grayscale = this.useGray;
    settings.invert = this.useInvert;
    settings.edge = this.useEdge;
    settings.sharpen = this.useSharpen;
    settings.contrast = this.contrastLevel;
    settings.sharpenStrength = this.sharpenLevel;
    return settings;
  }

  private setStatus(text: string): void {
    if (this.statusText !== text) {
      this.statusText = text;
    }
  }

  private setSide(text: string): void {
    if (this.sideText !== text) {
      this.sideText = text;
    }
  }

  private refreshPaneStatus(): void {
    const win = currentWindow();
    if (win === null) {
      this.setSide('窗口未就绪');
      return;
    }
    const pane = measureOtherPane(win);
    this.setSide(pane.split ? `镜像${pane.side}` : '未分屏');
    if (!pane.split && !this.running) {
      this.setStatus('请展开手机，并与另一个应用左右分屏。');
    }
  }

  private async ensurePermission(): Promise<boolean> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const manager = abilityAccessCtrl.createAtManager();
    const permissions: Array<Permissions> = ['ohos.permission.CUSTOM_SCREEN_CAPTURE'];
    const result = await manager.requestPermissionsFromUser(context, permissions);
    return result.authResults.length > 0 && result.authResults[0] === 0;
  }

  private async startMirror(): Promise<void> {
    try {
      const granted = await this.ensurePermission();
      if (!granted) {
        this.setStatus('需要允许获取屏幕图像后才能镜像。');
        return;
      }
    } catch (err) {
      this.setStatus(`申请截屏权限失败：${describeError(err as Object)}`);
      return;
    }
    this.running = true;
    this.frozen = false;
    this.setStatus('正在镜像另一侧画面');
    this.scheduleNext(0);
  }

  private stopMirror(): void {
    this.running = false;
    this.clearTimer();
    if (this.hasFrame) {
      this.setStatus('已停止镜像');
    }
  }

  private clearTimer(): void {
    if (this.timerId >= 0) {
      clearTimeout(this.timerId);
      this.timerId = -1;
    }
  }

  private scheduleNext(delay: number): void {
    this.clearTimer();
    if (!this.running || !this.pageVisible) {
      return;
    }
    this.timerId = setTimeout(() => {
      this.tick();
    }, delay);
  }

  private async tick(): Promise<void> {
    if (!this.running || !this.pageVisible || this.busy) {
      this.scheduleNext(FRAME_INTERVAL_MS);
      return;
    }
    this.busy = true;
    try {
      if (!this.frozen) {
        await this.captureFrame();
      }
    } catch (err) {
      const text = describeError(err as Object);
      hilog.error(DOMAIN, 'Mirror', 'capture failed: %{public}s', text);
      this.setStatus(`镜像失败：${text}`);
    } finally {
      this.busy = false;
      if (this.filterDirty) {
        this.filterDirty = false;
        await this.reprocess();
      }
      this.scheduleNext(FRAME_INTERVAL_MS);
    }
  }

  private async captureFrame(): Promise<void> {
    const win = currentWindow();
    if (win === null) {
      this.setStatus('窗口未就绪');
      return;
    }
    const pane = measureOtherPane(win);
    this.setSide(pane.split ? `镜像${pane.side}` : '未分屏');
    if (!pane.split) {
      this.setStatus('当前不是分屏。请与另一个应用并排显示。');
      return;
    }
    const cropped = await captureOtherPane(win);
    if (cropped === null) {
      return;
    }
    const previous = this.sourceMap;
    this.sourceMap = cropped;
    if (previous !== null) {
      previous.release();
    }
    await this.applyFilters();
  }

  private async reprocess(): Promise<void> {
    if (this.sourceMap === null) {
      return;
    }
    if (this.busy) {
      this.filterDirty = true;
      return;
    }
    this.busy = true;
    try {
      await this.applyFilters();
    } finally {
      this.busy = false;
    }
  }

  private async applyFilters(): Promise<void> {
    if (this.sourceMap === null) {
      return;
    }
    try {
      const rendered = await renderFiltered(this.sourceMap, this.settings());
      this.frameSink.push(rendered);
      if (!this.hasFrame) {
        this.hasFrame = true;
      }
    } catch (err) {
      const text = describeError(err as Object);
      hilog.error(DOMAIN, 'Mirror', 'filter failed: %{public}s', text);
      this.setStatus(`图像处理失败：${text}`);
    }
  }

  private releaseSource(): void {
    if (this.sourceMap !== null) {
      this.sourceMap.release();
      this.sourceMap = null;
    }
  }

  build() {
    Column() {
      Row() {
        Text('分屏对照')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor('#F4F7FB')
        Blank()
        Text(this.sideText)
          .fontSize(13)
          .fontColor('#9EC0E6')
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 10, bottom: 6 })

      Text(this.statusText)
        .fontSize(12)
        .fontColor('#C5D4E6')
        .width('100%')
        .padding({ left: 12, right: 12, bottom: 6 })

      MirrorSurface({ sink: this.frameSink })
        .layoutWeight(1)
        .width('100%')

      Column() {
        Row({ space: 8 }) {
          Button(this.running ? '停止' : '开始镜像')
            .layoutWeight(1)
            .height(36)
            .fontSize(14)
            .backgroundColor(this.running ? '#8C3A3A' : '#2F6FDB')
            .onClick(() => {
              if (this.running) {
                this.stopMirror();
              } else {
                this.startMirror();
              }
            })
          Button(this.frozen ? '继续' : '定格')
            .layoutWeight(1)
            .height(36)
            .fontSize(14)
            .enabled(this.running || this.hasFrame)
            .backgroundColor('#24384E')
            .onClick(() => {
              this.frozen = !this.frozen;
              this.setStatus(this.frozen ? '画面已定格，可继续调整显示效果' : '正在镜像另一侧画面');
            })
        }
        .width('100%')

        Flex({ wrap: FlexWrap.Wrap }) {
          Button('灰度')
            .height(32)
            .fontSize(13)
            .margin({ right: 8, bottom: 6 })
            .backgroundColor(this.useGray ? '#2F6FDB' : '#24384E')
            .fontColor('#F4F7FB')
            .onClick(() => {
              this.useGray = !this.useGray;
              this.reprocess();
            })
          Button('反色')
            .height(32)
            .fontSize(13)
            .margin({ right: 8, bottom: 6 })
            .backgroundColor(this.useInvert ? '#2F6FDB' : '#24384E')
            .fontColor('#F4F7FB')
            .onClick(() => {
              this.useInvert = !this.useInvert;
              this.reprocess();
            })
          Button('锐化')
            .height(32)
            .fontSize(13)
            .margin({ right: 8, bottom: 6 })
            .backgroundColor(this.useSharpen ? '#2F6FDB' : '#24384E')
            .fontColor('#F4F7FB')
            .onClick(() => {
              this.useSharpen = !this.useSharpen;
              this.reprocess();
            })
          Button('边缘')
            .height(32)
            .fontSize(13)
            .margin({ right: 8, bottom: 6 })
            .backgroundColor(this.useEdge ? '#2F6FDB' : '#24384E')
            .fontColor('#F4F7FB')
            .onClick(() => {
              this.useEdge = !this.useEdge;
              this.reprocess();
            })
        }
        .width('100%')
        .margin({ top: 8 })

        Row() {
          Text('对比度')
            .fontSize(12)
            .fontColor('#D5E2F0')
            .width(52)
          Slider({
            value: this.contrastLevel,
            min: 1,
            max: 2.6,
            step: 0.1,
            style: SliderStyle.InSet
          })
            .layoutWeight(1)
            .onChange((value: number, mode: SliderChangeMode) => {
              this.contrastLevel = value;
              if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                this.reprocess();
              }
            })
          Text(this.contrastLevel.toFixed(1))
            .fontSize(12)
            .fontColor('#9EC0E6')
            .width(32)
        }
        .width('100%')
        .margin({ top: 4 })

        Row() {
          Text('锐化')
            .fontSize(12)
            .fontColor('#D5E2F0')
            .width(52)
          Slider({
            value: this.sharpenLevel,
            min: 0.2,
            max: 2,
            step: 0.1,
            style: SliderStyle.InSet
          })
            .layoutWeight(1)
            .onChange((value: number, mode: SliderChangeMode) => {
              this.sharpenLevel = value;
              if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                this.reprocess();
              }
            })
          Text(this.sharpenLevel.toFixed(1))
            .fontSize(12)
            .fontColor('#9EC0E6')
            .width(32)
        }
        .width('100%')
      }
      .width('100%')
      .padding(10)
      .backgroundColor('#132333')
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#102033')
  }
}
