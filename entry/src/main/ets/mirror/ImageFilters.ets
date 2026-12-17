import { image } from '@kit.ImageKit';
import { taskpool } from '@kit.ArkTS';

export interface FilterSettings {
  grayscale: boolean;
  invert: boolean;
  edge: boolean;
  sharpen: boolean;
  contrast: number;
  sharpenStrength: number;
}

export function defaultFilters(): FilterSettings {
  const settings: FilterSettings = {
    grayscale: true,
    invert: false,
    edge: false,
    sharpen: true,
    contrast: 1.4,
    sharpenStrength: 0.8
  };
  return settings;
}

@Concurrent
function filterBufferTask(
  pixels: ArrayBuffer,
  width: number,
  height: number,
  grayscale: boolean,
  invert: boolean,
  edge: boolean,
  sharpen: boolean,
  contrast: number,
  sharpenStrength: number
): ArrayBuffer {
  const clampByte = (value: number): number => {
    if (value < 0) {
      return 0;
    }
    if (value > 255) {
      return 255;
    }
    return Math.round(value);
  };
  const luminance = (b: number, g: number, r: number): number => {
    return 0.114 * b + 0.587 * g + 0.299 * r;
  };

  const src = new Uint8Array(pixels);
  const data = new Uint8Array(src.length);
  data.set(src);

  if (grayscale || edge) {
    for (let i = 0; i < data.length; i += 4) {
      const gray = clampByte(luminance(data[i], data[i + 1], data[i + 2]));
      data[i] = gray;
      data[i + 1] = gray;
      data[i + 2] = gray;
    }
  }

  if (contrast !== 1) {
    for (let i = 0; i < data.length; i += 4) {
      data[i] = clampByte((data[i] - 128) * contrast + 128);
      data[i + 1] = clampByte((data[i + 1] - 128) * contrast + 128);
      data[i + 2] = clampByte((data[i + 2] - 128) * contrast + 128);
    }
  }

  if (sharpen && !edge) {
    const out = new Uint8Array(data.length);
    out.set(data);
    const center = 1 + 4 * sharpenStrength;
    const stride = width * 4;
    for (let y = 1; y < height - 1; y++) {
      for (let x = 1; x < width - 1; x++) {
        const idx = (y * width + x) * 4;
        for (let c = 0; c < 3; c++) {
          const sum = data[idx + c] * center
            - data[idx - 4 + c] * sharpenStrength
            - data[idx + 4 + c] * sharpenStrength
            - data[idx - stride + c] * sharpenStrength
            - data[idx + stride + c] * sharpenStrength;
          out[idx + c] = clampByte(sum);
        }
      }
    }
    data.set(out);
  }

  if (edge) {
    const out = new Uint8Array(data.length);
    out.set(data);
    for (let y = 1; y < height - 1; y++) {
      for (let x = 1; x < width - 1; x++) {
        const idx = (y * width + x) * 4;
        let sum = 0;
        for (let ky = -1; ky <= 1; ky++) {
          for (let kx = -1; kx <= 1; kx++) {
            const n = ((y + ky) * width + (x + kx)) * 4;
            const weight = (kx === 0 && ky === 0) ? 8 : -1;
            sum += luminance(data[n], data[n + 1], data[n + 2]) * weight;
          }
        }
        const edgeValue = clampByte(Math.abs(sum));
        out[idx] = edgeValue;
        out[idx + 1] = edgeValue;
        out[idx + 2] = edgeValue;
      }
    }
    data.set(out);
  }

  if (invert) {
    for (let i = 0; i < data.length; i += 4) {
      data[i] = 255 - data[i];
      data[i + 1] = 255 - data[i + 1];
      data[i + 2] = 255 - data[i + 2];
    }
  }

  return data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
}

export async function renderFiltered(source: image.PixelMap, settings: FilterSettings): Promise<image.PixelMap> {
  const info = source.getImageInfoSync();
  const width = info.size.width;
  const height = info.size.height;
  const area: image.PositionArea = {
    pixels: new ArrayBuffer(width * height * 4),
    offset: 0,
    stride: width * 4,
    region: {
      x: 0,
      y: 0,
      size: { width: width, height: height }
    }
  };
  source.readPixelsSync(area);
  const task = new taskpool.Task(
    filterBufferTask,
    area.pixels,
    width,
    height,
    settings.grayscale,
    settings.invert,
    settings.edge,
    settings.sharpen,
    settings.contrast,
    settings.sharpenStrength
  );
  const processed = await taskpool.execute(task) as ArrayBuffer;
  const created = image.createPixelMapSync(processed, {
    editable: true,
    srcPixelFormat: image.PixelMapFormat.BGRA_8888,
    pixelFormat: image.PixelMapFormat.BGRA_8888,
    size: { width: width, height: height }
  });
  return created;
}
