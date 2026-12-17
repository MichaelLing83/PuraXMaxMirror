import { BusinessError } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { display, screenshot, window } from '@kit.ArkUI';

export interface CropRegion {
  x: number;
  y: number;
  width: number;
  height: number;
  split: boolean;
  side: string;
}

export function describeError(err: Object): string {
  const error = err as BusinessError;
  if (error.code !== undefined && error.code !== null) {
    return `${error.code}: ${error.message}`;
  }
  return JSON.stringify(err);
}

export function currentWindow(): window.Window | null {
  const stage = AppStorage.get('windowStage') as window.WindowStage | undefined;
  if (stage === undefined || stage === null) {
    return null;
  }
  return stage.getMainWindowSync();
}

export function measureOtherPane(win: window.Window): CropRegion {
  const rect = win.getWindowProperties().windowRect;
  const screen = display.getDefaultDisplaySync();
  const screenW = screen.width;
  const screenH = screen.height;
  const leftSpace = rect.left;
  const rightSpace = screenW - (rect.left + rect.width);
  const topSpace = rect.top;
  const bottomSpace = screenH - (rect.top + rect.height);
  const coversMost = rect.width > screenW * 0.86 && rect.height > screenH * 0.86;

  const region: CropRegion = {
    x: 0,
    y: 0,
    width: screenW,
    height: screenH,
    split: false,
    side: '未分屏'
  };

  if (coversMost) {
    return region;
  }

  if (rightSpace >= leftSpace && rightSpace > screenW * 0.12) {
    region.x = rect.left + rect.width;
    region.y = Math.max(0, rect.top);
    region.width = rightSpace;
    region.height = Math.min(rect.height, screenH - region.y);
    region.split = true;
    region.side = '右侧';
    return region;
  }
  if (leftSpace > screenW * 0.12) {
    region.x = 0;
    region.y = Math.max(0, rect.top);
    region.width = leftSpace;
    region.height = Math.min(rect.height, screenH - region.y);
    region.split = true;
    region.side = '左侧';
    return region;
  }
  if (bottomSpace >= topSpace && bottomSpace > screenH * 0.12) {
    region.x = Math.max(0, rect.left);
    region.y = rect.top + rect.height;
    region.width = Math.min(rect.width, screenW - region.x);
    region.height = bottomSpace;
    region.split = true;
    region.side = '下方';
    return region;
  }
  if (topSpace > screenH * 0.12) {
    region.x = Math.max(0, rect.left);
    region.y = 0;
    region.width = Math.min(rect.width, screenW - region.x);
    region.height = topSpace;
    region.split = true;
    region.side = '上方';
    return region;
  }
  return region;
}

function clampRegion(region: CropRegion, shotW: number, shotH: number, screenW: number, screenH: number): CropRegion {
  const sx = screenW > 0 ? shotW / screenW : 1;
  const sy = screenH > 0 ? shotH / screenH : 1;
  let x = Math.floor(region.x * sx);
  let y = Math.floor(region.y * sy);
  let width = Math.floor(region.width * sx);
  let height = Math.floor(region.height * sy);
  if (x < 0) {
    x = 0;
  }
  if (y < 0) {
    y = 0;
  }
  if (x >= shotW) {
    x = Math.max(0, shotW - 1);
  }
  if (y >= shotH) {
    y = Math.max(0, shotH - 1);
  }
  if (x + width > shotW) {
    width = shotW - x;
  }
  if (y + height > shotH) {
    height = shotH - y;
  }
  if (width < 1) {
    width = 1;
  }
  if (height < 1) {
    height = 1;
  }
  const clipped: CropRegion = {
    x: x,
    y: y,
    width: width,
    height: height,
    split: region.split,
    side: region.side
  };
  return clipped;
}

export async function captureOtherPane(win: window.Window): Promise<image.PixelMap | null> {
  const pane = measureOtherPane(win);
  if (!pane.split) {
    return null;
  }
  const shot = await screenshot.capture({ displayId: 0 });
  try {
    const info = shot.getImageInfoSync();
    const screen = display.getDefaultDisplaySync();
    const clipped = clampRegion(pane, info.size.width, info.size.height, screen.width, screen.height);
    const area: image.PositionArea = {
      pixels: new ArrayBuffer(clipped.width * clipped.height * 4),
      offset: 0,
      stride: clipped.width * 4,
      region: {
        x: clipped.x,
        y: clipped.y,
        size: { width: clipped.width, height: clipped.height }
      }
    };
    shot.readPixelsSync(area);
    const cropped = image.createPixelMapSync(area.pixels, {
      editable: true,
      srcPixelFormat: image.PixelMapFormat.BGRA_8888,
      pixelFormat: image.PixelMapFormat.BGRA_8888,
      size: { width: clipped.width, height: clipped.height }
    });
    // Keep processing light so the UI thread / compositor are less likely to stutter.
    const maxWidth = 480;
    if (clipped.width > maxWidth) {
      const ratio = maxWidth / clipped.width;
      await cropped.scale(ratio, ratio);
    }
    return cropped;
  } finally {
    shot.release();
  }
}
