"""Keep a worker's concurrent video jobs from stacking decoder memory."""

from pathlib import Path
from struct import unpack
from threading import Lock


video_decode_lock = Lock()


def normalize_quicktime(source: Path):
    # Some Live Photos include an empty hidden movie before the final index.
    # Hide those headers in the worker's temporary copy without shifting offsets.
    length = source.stat().st_size
    with source.open("r+b") as movie:
        if movie.read(12)[4:] != b"ftypqt  ":
            return
        hidden_headers = []
        offset = 0
        while offset + 8 <= length:
            movie.seek(offset)
            size, kind = unpack(">I4s", movie.read(8))
            header_size = 8
            if size == 1 and offset + 16 <= length:
                size, = unpack(">Q", movie.read(8))
                header_size = 16
            elif size == 0:
                size = length - offset
            if size < header_size or offset + size > length:
                return
            if kind == b"moov":
                for header in hidden_headers:
                    movie.seek(header)
                    movie.write(b"free")
                return
            if kind == b"hoov":
                hidden_headers.append(offset + 4)
            offset += size
