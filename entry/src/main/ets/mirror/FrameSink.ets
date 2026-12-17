import { image } from '@kit.ImageKit';

export type FrameHandler = (pixelMap: image.PixelMap) => void;

/**
 * Push decoded frames into MirrorSurface without putting @State on the page root.
 * That keeps the toolbar from rebuilding on every capture.
 */
export class FrameSink {
  handler: FrameHandler | undefined = undefined;

  push(pixelMap: image.PixelMap): void {
    if (this.handler !== undefined) {
      this.handler(pixelMap);
    } else {
      pixelMap.release();
    }
  }
}
