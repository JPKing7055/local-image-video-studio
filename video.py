"""只複製 H.264 封包，重新封裝後逐格驗證。"""
import hashlib
import sys
from fractions import Fraction

import av


def save_thumbnail(frame, target):
    image = frame.to_image()
    image.thumbnail((240, 240))
    image.save(target, format="PNG")


def rebuild_thumbnail(source, target):
    with av.open(source, format="mp4") as container:
        frame = next(container.decode(video=0))
        if frame.is_corrupt:
            raise ValueError("影片第一格損壞")
        save_thumbnail(frame, target)


def inspect_frames(path, width, height, count, poster=None):
    digest = hashlib.sha256()
    with av.open(path, format="mp4") as container:
        stream = container.streams.video[0]
        if stream.codec_context.name != "h264" or stream.average_rate != 16:
            raise ValueError("影片編碼或幀率不符")
        if poster:
            for tags in (container.metadata, stream.metadata):
                if any(k.lower() not in {"major_brand", "minor_version", "compatible_brands",
                                         "encoder", "language", "handler_name", "vendor_id"}
                       for k in tags):
                    raise ValueError("影片仍有附加資訊")
        frames = 0
        for frame in container.decode(stream):
            if (frame.is_corrupt or (frame.width, frame.height) != (width, height)
                    or frame.pts * frame.time_base != Fraction(frames, 16)):
                raise ValueError("影片損壞或時間軸異常")
            digest.update(frame.to_ndarray(format="rgb24").tobytes())
            if poster and not frames:
                save_thumbnail(frame, poster)
            frames += 1
        if frames != count:
            raise ValueError("影格數不符")
    return digest.digest()


def clean(source, target, poster, width, height, count):
    with av.open(source, format="mp4") as src, av.open(target, "w", format="mp4") as dst:
        video = src.streams.video[0]
        out = dst.add_stream_from_template(video)
        out.metadata.clear()
        dst.metadata.clear()
        for packet in src.demux(video):
            if packet.dts is not None:
                packet.stream = out
                dst.mux(packet)
    if inspect_frames(source, width, height, count) != inspect_frames(target, width, height, count, poster):
        raise ValueError("影片畫面不一致")


if __name__ == "__main__":
    if sys.argv[1] == "--thumbnail":
        rebuild_thumbnail(*sys.argv[2:4])
    else:
        clean(*sys.argv[1:4], *map(int, sys.argv[4:7]))
