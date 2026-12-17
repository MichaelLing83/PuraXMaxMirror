import { image } from '@kit.ImageKit';
import { FrameSink } from './FrameSink';

/**
 * Draws frames on a Canvas without per-frame @State updates.
 * That avoids rebuilding the page tree on every capture.
 */
@Component
export struct MirrorSurface {
  sink: FrameSink = new FrameSink();
  // When true, scale to fill the view (may crop); otherwise letterbox.
  @Prop @Watch('onCoverChange') cover: boolean = false;
  @State private waiting: boolean = true;
  private renderSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.renderSettings);
  private viewW: number = 0;
  private viewH: number = 0;
  private lastMap: image.PixelMap | null = null;
  private ready: boolean = false;

  onCoverChange(): void {
    if (this.lastMap !== null) {
      this.paint(this.lastMap);
    }
  }

  aboutToAppear(): void {
    this.sink.handler = (pixelMap: image.PixelMap) => {
      this.drawFrame(pixelMap);
    };
  }

  aboutToDisappear(): void {
    this.sink.handler = undefined;
    this.releaseLast();
  }

  private releaseLast(): void {
    if (this.lastMap !== null) {
      this.lastMap.release();
      this.lastMap = null;
    }
  }

  private paint(pixelMap: image.PixelMap): void {
    if (!this.ready || this.viewW <= 0 || this.viewH <= 0) {
      return;
    }
    const info = pixelMap.getImageInfoSync();
    const srcW = info.size.width;
    const srcH = info.size.height;
    if (srcW <= 0 || srcH <= 0) {
      return;
    }
    const scale = this.cover ?
      Math.max(this.viewW / srcW, this.viewH / srcH) :
      Math.min(this.viewW / srcW, this.viewH / srcH);
    const drawW = srcW * scale;
    const drawH = srcH * scale;
    const dx = (this.viewW - drawW) / 2;
    const dy = (this.viewH - drawH) / 2;
    this.ctx.clearRect(0, 0, this.viewW, this.viewH);
    this.ctx.drawImage(pixelMap, dx, dy, drawW, drawH);
  }

  private drawFrame(pixelMap: image.PixelMap): void {
    const previous = this.lastMap;
    const isSame = previous === pixelMap;
    this.lastMap = pixelMap;
    if (this.waiting) {
      this.waiting = false;
    }
    this.paint(pixelMap);
    if (!isSame && previous !== null) {
      previous.release();
    }
  }

  build() {
    Stack() {
      Canvas(this.ctx)
        .width('100%')
        .height('100%')
        .onReady(() => {
          this.ready = true;
          if (this.lastMap !== null) {
            this.paint(this.lastMap);
          }
        })
        .onAreaChange((_old, area) => {
          this.viewW = Number(area.width);
          this.viewH = Number(area.height);
          if (this.ready && this.lastMap !== null) {
            this.paint(this.lastMap);
          }
        })

      Column() {
        Text('另一侧画面会显示在这里')
          .fontSize(15)
          .fontColor('#D5E2F0')
        Text('灰度、对比度和锐化用来突出文字与边缘，方便在原画面里定位内容。')
          .fontSize(12)
          .fontColor('#8FA6BE')
          .margin({ top: 8 })
          .textAlign(TextAlign.Center)
          .padding({ left: 16, right: 16 })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .opacity(this.waiting ? 1 : 0)
      .hitTestBehavior(HitTestMode.None)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0B1520')
  }
}
