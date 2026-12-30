// Photos and clips of the duck's picture. The app writes them to the phone's gallery (window.DuckGallery).

const FRAME_RATE = 25;
const BITS_PER_SECOND = 5_000_000;
const CHUNK_MS = 1000; // Written out as it goes, so little is lost when the app is closed.
export const MAX_CLIP_MS = 10 * 60 * 1000;
const PHOTO_QUALITY = 0.93;
// MP4 first: every gallery and chat app takes it. Older phones can only make WebM.
const CLIP_TYPES = ['video/mp4;codecs=avc1.42E01F', 'video/mp4', 'video/webm;codecs=vp8', 'video/webm'];

export const pickClipType = isSupported => CLIP_TYPES.find(isSupported) || null;
/** The size of the picture once it is turned upright. */
export function uprightSize(width, height, turn) {
  return turn % 180 === 0 ? {width, height} : {width: height, height: width};
}
export function clockText(ms) {
  const seconds = Math.floor(ms / 1000);
  return Math.floor(seconds / 60) + ':' + String(seconds % 60).padStart(2, '0');
}

function drawUpright(canvas, video, turn) {
  const pen = canvas.getContext('2d', {alpha: false});
  pen.setTransform(1, 0, 0, 1, canvas.width / 2, canvas.height / 2);
  pen.rotate(turn * Math.PI / 180);
  // Scaled to the canvas: a stream may change its size on the way.
  const {width, height} = uprightSize(canvas.width, canvas.height, turn);
  pen.drawImage(video, -width / 2, -height / 2, width, height);
}
function canvasFor(video, turn) {
  if (!video.videoWidth) throw new Error('还没有画面');
  return Object.assign(document.createElement('canvas'), uprightSize(video.videoWidth, video.videoHeight, turn));
}
function toBase64(blob) {
  return new Promise((done, fail) => {
    const reader = new FileReader();
    reader.onload = () => done(reader.result.slice(reader.result.lastIndexOf(',') + 1));
    reader.onerror = () => fail(new Error('画面读不出来'));
    reader.readAsDataURL(blob);
  });
}

/** One file in the gallery. It shows up there only once it is finished. */
class GalleryFile {
  #gallery;
  #id;
  constructor(gallery, type) {
    if (!gallery) throw new Error('只能在 App 里保存');
    if (!gallery.isSupported()) throw new Error('手机系统太旧，存不了');
    this.#gallery = gallery;
    this.#id = gallery.open(type.split(';')[0]);
    if (!this.#id) throw new Error('存不进相册');
  }
  async append(blob) {
    if (!this.#gallery.append(this.#id, await toBase64(blob))) throw new Error('存不进去，手机空间可能满了');
  }
  finish() { if (!this.#gallery.finish(this.#id)) throw new Error('没能存进相册'); }
  discard() { this.#gallery.discard(this.#id); }
}

export async function takePhoto(video, turn, gallery) {
  const canvas = canvasFor(video, turn);
  drawUpright(canvas, video, turn);
  const blob = await new Promise(done => canvas.toBlob(done, 'image/jpeg', PHOTO_QUALITY));
  if (!blob) throw new Error('画面读不出来');
  const file = new GalleryFile(gallery, 'image/jpeg');
  try { await file.append(blob); file.finish(); } catch (error) { file.discard(); throw error; }
}

/**
 * Records until stop(). `done` resolves once the clip is in the gallery: true when it is complete, false when
 * the phone stopped taking data on the way. It rejects when nothing could be kept.
 */
export class Clip {
  #recorder;
  #timer = 0;
  #startedAt = performance.now();
  constructor(video, turn, gallery) {
    const type = window.MediaRecorder && pickClipType(name => MediaRecorder.isTypeSupported(name));
    if (!type) throw new Error('这台手机录不了像');
    const canvas = canvasFor(video, turn);
    drawUpright(canvas, video, turn);
    const stream = canvas.captureStream(FRAME_RATE);
    const recorder = this.#recorder = new MediaRecorder(stream, {mimeType: type, videoBitsPerSecond: BITS_PER_SECOND});
    const file = new GalleryFile(gallery, type);
    let writing = Promise.resolve(), hasData = false, isCut = false;
    this.done = new Promise((done, fail) => {
      recorder.ondataavailable = ({data}) => {
        if (!data.size) return;
        writing = writing.then(async () => {
          if (isCut) return; // A gap would spoil the file.
          try { await file.append(data); hasData = true; } catch { isCut = true; this.stop(); }
        });
      };
      recorder.onerror = () => this.stop();
      recorder.onstop = () => {
        this.#end(stream);
        writing.then(() => {
          if (!hasData) throw new Error(isCut ? '存不进去，手机空间可能满了' : '什么也没录到');
          file.finish();
          return !isCut;
        }).then(done, error => { file.discard(); fail(error); });
      };
    });
    this.done.catch(() => {}); // Whoever started the clip reports it.
    try { recorder.start(CHUNK_MS); } catch (error) { this.#end(stream); file.discard(); throw error; }
    this.#timer = setInterval(() => {
      if (this.length >= MAX_CLIP_MS) return this.stop();
      if (video.videoWidth) drawUpright(canvas, video, turn);
    }, 1000 / FRAME_RATE);
  }
  get length() { return performance.now() - this.#startedAt; }
  stop() { if (this.#recorder.state !== 'inactive') this.#recorder.stop(); }
  #end(stream) {
    clearInterval(this.#timer);
    for (const track of stream.getTracks()) track.stop();
  }
}
