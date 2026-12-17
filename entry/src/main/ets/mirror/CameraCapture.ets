import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { camera } from '@kit.CameraKit';
import { image } from '@kit.ImageKit';
import { display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describeError } from './MirrorCapture';

const DOMAIN = 0x0000;
const MAX_WIDTH = 480;

export type CameraFrameHandler = (pixelMap: image.PixelMap) => void;

/**
 * Opens a camera preview stream into ImageReceiver and delivers throttled PixelMaps.
 */
export class CameraCapture {
  onFrame: CameraFrameHandler | undefined = undefined;
  useFront: boolean = false;

  private manager: camera.CameraManager | null = null;
  private input: camera.CameraInput | null = null;
  private preview: camera.PreviewOutput | null = null;
  private session: camera.PhotoSession | null = null;
  private receiver: image.ImageReceiver | null = null;
  private active: boolean = false;
  private handling: boolean = false;
  private lastAcceptMs: number = 0;
  private minIntervalMs: number = 200;

  setMinInterval(ms: number): void {
    this.minIntervalMs = ms;
  }

  async start(context: common.Context): Promise<void> {
    await this.stop();
    this.manager = camera.getCameraManager(context);
    const devices = this.manager.getSupportedCameras();
    if (devices.length === 0) {
      throw new Error('没有可用相机');
    }
    const wanted = this.useFront ? camera.CameraPosition.CAMERA_POSITION_FRONT :
      camera.CameraPosition.CAMERA_POSITION_BACK;
    let device: camera.CameraDevice = devices[0];
    for (let i = 0; i < devices.length; i++) {
      if (devices[i].cameraPosition === wanted) {
        device = devices[i];
        break;
      }
    }

    this.input = this.manager.createCameraInput(device);
    await this.input.open();

    const capability = this.manager.getSupportedOutputCapability(device, camera.SceneMode.NORMAL_PHOTO);
    const profile = pickPreviewProfile(capability.previewProfiles);
    if (profile === null) {
      throw new Error('没有可用的预览规格');
    }

    this.receiver = image.createImageReceiver(profile.size, image.ImageFormat.JPEG, 8);
    const surfaceId = await this.receiver.getReceivingSurfaceId();
    this.preview = this.manager.createPreviewOutput(profile, surfaceId);
    this.bindReceiver(this.receiver);

    const session = this.manager.createSession(camera.SceneMode.NORMAL_PHOTO) as camera.PhotoSession;
    this.session = session;
    session.beginConfig();
    session.addInput(this.input);
    session.addOutput(this.preview);
    await session.commitConfig();
    await session.start();
    this.active = true;
  }

  async stop(): Promise<void> {
    this.active = false;
    this.onFrame = undefined;
    const receiver = this.receiver;
    this.receiver = null;
    if (receiver !== null) {
      try {
        receiver.off('imageArrival');
      } catch (_err) {
      }
      try {
        receiver.release();
      } catch (_err) {
      }
    }

    const session = this.session;
    this.session = null;
    if (session !== null) {
      try {
        await session.stop();
      } catch (_err) {
      }
      try {
        await session.release();
      } catch (_err) {
      }
    }

    const preview = this.preview;
    this.preview = null;
    if (preview !== null) {
      try {
        await preview.release();
      } catch (_err) {
      }
    }

    const input = this.input;
    this.input = null;
    if (input !== null) {
      try {
        await input.close();
      } catch (_err) {
      }
    }
    this.manager = null;
    this.handling = false;
  }

  private bindReceiver(receiver: image.ImageReceiver): void {
    receiver.on('imageArrival', () => {
      this.consumeFrame(receiver);
    });
  }

  private consumeFrame(receiver: image.ImageReceiver): void {
    receiver.readNextImage(async (err: BusinessError, nextImage: image.Image) => {
      if (err || nextImage === undefined) {
        return;
      }
      const now = Date.now();
      const skip = !this.active || this.handling || this.onFrame === undefined ||
        (now - this.lastAcceptMs < this.minIntervalMs);
      if (skip) {
        try {
          await nextImage.release();
        } catch (_releaseErr) {
        }
        return;
      }

      this.handling = true;
      this.lastAcceptMs = now;
      try {
        const pixelMap = await imageFromCameraFrame(nextImage, this.preview, this.useFront);
        if (pixelMap !== null && this.onFrame !== undefined && this.active) {
          this.onFrame(pixelMap);
        } else if (pixelMap !== null) {
          pixelMap.release();
        }
      } catch (frameErr) {
        hilog.error(DOMAIN, 'Camera', 'frame failed: %{public}s', describeError(frameErr as Object));
      } finally {
        try {
          await nextImage.release();
        } catch (_releaseErr) {
        }
        this.handling = false;
      }
    });
  }
}

function pickPreviewProfile(profiles: Array<camera.Profile>): camera.Profile | null {
  if (profiles.length === 0) {
    return null;
  }
  const yuv = profiles.filter((item: camera.Profile) =>
    item.format === camera.CameraFormat.CAMERA_FORMAT_YUV_420_SP);
  const list = yuv.length > 0 ? yuv : profiles;
  list.sort((a: camera.Profile, b: camera.Profile) => {
    return Math.abs(a.size.width - 720) - Math.abs(b.size.width - 720);
  });
  return list[0];
}

async function imageFromCameraFrame(
  nextImage: image.Image,
  preview: camera.PreviewOutput | null,
  useFront: boolean
): Promise<image.PixelMap | null> {
  const component = await nextImage.getComponent(image.ComponentType.JPEG);
  if (component.byteBuffer === undefined) {
    return null;
  }
  const width = nextImage.size.width;
  const height = nextImage.size.height;
  const stride = component.rowStride > 0 ? component.rowStride : width;
  let pixelMap: image.PixelMap;
  if (stride === width) {
    pixelMap = await image.createPixelMap(component.byteBuffer, {
      size: { width: width, height: height },
      srcPixelFormat: image.PixelMapFormat.NV21
    });
  } else {
    pixelMap = await image.createPixelMap(component.byteBuffer, {
      size: { width: stride, height: height },
      srcPixelFormat: image.PixelMapFormat.NV21
    });
    pixelMap.cropSync({ x: 0, y: 0, size: { width: width, height: height } });
  }

  try {
    const screen = display.getDefaultDisplaySync();
    const displayRotation = screen.rotation * camera.ImageRotation.ROTATION_90;
    let degrees = 0;
    if (preview !== null) {
      degrees = preview.getPreviewRotation(displayRotation);
    }
    if (useFront && (displayRotation === 90 || displayRotation === 270)) {
      degrees = (degrees + 180) % 360;
    }
    if (degrees !== 0) {
      await pixelMap.rotate(degrees);
    }
    if (useFront) {
      await pixelMap.flip(true, false);
    }
  } catch (_orientErr) {
  }

  const info = pixelMap.getImageInfoSync();
  if (info.size.width > MAX_WIDTH) {
    const ratio = MAX_WIDTH / info.size.width;
    await pixelMap.scale(ratio, ratio);
  }
  return pixelMap;
}
