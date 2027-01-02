#!/usr/bin/env python3
"""Serveur Jellyfin simulé pour les contrôles de l'appli Mac, sans .NET.

    python3 macos-native/tools/demo_server.py 8097
"""
from __future__ import annotations

import json
import os
import struct
import subprocess
import sys
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8097
ROOT = os.path.dirname(os.path.abspath(__file__))
VIDEO = os.path.join(ROOT, "demo.mp4")


def ensure_video() -> bytes:
    """MP4 H.264/AAC : AVPlayer et mpv le lisent tous les deux."""
    if os.path.exists(VIDEO) and os.path.getsize(VIDEO) > 1000:
        with open(VIDEO, "rb") as handle:
            return handle.read()
    ffmpeg = "ffmpeg"
    try:
        subprocess.check_call(
            [
                ffmpeg, "-y",
                "-f", "lavfi", "-i", "testsrc=size=640x360:rate=24",
                "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100",
                "-t", "8",
                "-c:v", "libx264", "-pix_fmt", "yuv420p", "-profile:v", "baseline",
                "-c:a", "aac", "-b:a", "96k", "-movflags", "+faststart",
                VIDEO,
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"demo.mp4 manquant et ffmpeg indisponible : {error}") from error
    with open(VIDEO, "rb") as handle:
        return handle.read()


def png(width: int, height: int, rgb: tuple[int, int, int]) -> bytes:
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw, 6))
        + chunk(b"IEND", b"")
    )


TITLES = [
    ("horizon", "Horizon perdu", "Movie", 134, 2025, 0.0, True),
    ("marees", "Les Marées d’Orion", "Movie", 118, 2024, 0.42, False),
    ("neon", "Ville néon", "Movie", 112, 2023, 0.0, False),
    ("veilleurs", "Les Veilleurs", "Series", 52, 2023, 0.0, True),
]


def item(entry):
    ident, name, kind, minutes, year, progress, favorite = entry
    ticks = minutes * 60 * 10_000_000
    return {
        "Id": ident,
        "Name": name,
        "Type": kind,
        "Overview": "Un titre du catalogue de démonstration OptiFin.",
        "ProductionYear": year,
        "RunTimeTicks": ticks,
        "CommunityRating": 7.8,
        "OfficialRating": "12",
        "ImageTags": {"Primary": "p", "Thumb": "t", "Logo": "l"},
        "BackdropImageTags": ["b"],
        "UserData": {
            "IsFavorite": favorite,
            "Played": False,
            "PlayedPercentage": progress * 100,
            "PlaybackPositionTicks": int(ticks * progress),
        },
        "MediaStreams": [
            {"Type": "Video", "Codec": "h264", "Width": 640, "Height": 360, "VideoRangeType": "SDR"},
            {"Type": "Audio", "Codec": "aac", "Channels": 2},
        ],
        "ChildCount": 1 if kind == "Series" else None,
    }


CATALOG = [item(entry) for entry in TITLES]
MOVIES = [row for row in CATALOG if row["Type"] == "Movie"]
SERIES = [row for row in CATALOG if row["Type"] == "Series"]
VIEWS = [
    {"Id": "lib-films", "Name": "Films", "Type": "CollectionFolder", "CollectionType": "movies", "ImageTags": {"Primary": "p"}},
    {"Id": "lib-series", "Name": "Séries", "Type": "CollectionFolder", "CollectionType": "tvshows", "ImageTags": {"Primary": "p"}},
]
EPISODE = {
    "Id": "veilleurs-s1e1",
    "Name": "Le signal",
    "Type": "Episode",
    "SeriesId": "veilleurs",
    "SeriesName": "Les Veilleurs",
    "SeasonId": "veilleurs-s1",
    "IndexNumber": 1,
    "ParentIndexNumber": 1,
    "RunTimeTicks": 52 * 60 * 10_000_000,
    "ImageTags": {"Primary": "p"},
    "SeriesPrimaryImageTag": "p",
    "ParentBackdropItemId": "veilleurs",
    "ParentBackdropImageTags": ["b"],
    "UserData": {"Played": False, "PlaybackPositionTicks": 0},
}


def result(items):
    return {"Items": items, "TotalRecordCount": len(items)}


class Handler(BaseHTTPRequestHandler):
    video = b""

    def log_message(self, fmt, *args):
        sys.stderr.write("demo %s\n" % (fmt % args))

    def _send_video(self):
        data = self.video
        start, end = 0, len(data) - 1
        status = 200
        header = self.headers.get("Range")
        if header and header.startswith("bytes="):
            spec = header.split("=", 1)[1]
            left, _, right = spec.partition("-")
            if left:
                start = int(left)
            if right:
                end = int(right)
            end = min(end, len(data) - 1)
            start = min(start, end)
            status = 206
        chunk = data[start:end + 1]
        self.send_response(status)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(len(chunk)))
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(data)}")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(chunk)

    def _send(self, code, body, content_type):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_HEAD(self):
        self.do_GET()

    def do_POST(self):
        self.do_GET()

    def do_DELETE(self):
        self._send(204, b"", "text/plain")

    def do_GET(self):
        parsed = urlparse(self.path)
        path = parsed.path.strip("/")
        query = {key: values[0] for key, values in parse_qs(parsed.query).items()}
        if path.startswith("Videos/") and path.endswith("/stream"):
            self._send_video()
            return
        if "/Images/" in path:
            self._send(200, png(320, 180, (30, 60, 110)), "image/png")
            return
        body = None
        if path == "System/Info/Public":
            body = {"Id": "demo-server", "ServerName": "Maison", "Version": "10.10.7", "ProductName": "Jellyfin Server"}
        elif path == "Users/Public":
            body = [{"Id": "u1", "Name": "Léa", "HasPassword": True}]
        elif path == "QuickConnect/Enabled":
            self._send(200, b"false", "text/plain")
            return
        elif path == "Users/AuthenticateByName":
            body = {"User": {"Id": "u1", "Name": "Léa"}, "AccessToken": "demo-token"}
        elif path.endswith("/Views"):
            body = result(VIEWS)
        elif path.endswith("/Items/Resume"):
            body = result([row for row in MOVIES if row["UserData"]["PlayedPercentage"] > 0])
        elif path.endswith("/Items/Latest"):
            body = SERIES if query.get("ParentId") == "lib-series" else MOVIES
        elif path == "Shows/NextUp":
            body = result([EPISODE])
        elif path.startswith("Shows/") and path.endswith("/Seasons"):
            body = result([{"Id": "veilleurs-s1", "Name": "Saison 1", "Type": "Season", "SeriesId": "veilleurs", "IndexNumber": 1, "ImageTags": {"Primary": "p"}}])
        elif path.startswith("Shows/") and path.endswith("/Episodes"):
            body = result([EPISODE])
        elif path.endswith("/PlaybackInfo"):
            ident = path.split("/")[1]
            body = {
                "PlaySessionId": "demo",
                "MediaSources": [{
                    "Id": ident,
                    "Container": "mp4",
                    "SupportsDirectPlay": True,
                    "SupportsDirectStream": True,
                    "DefaultAudioStreamIndex": 1,
                    "RunTimeTicks": 8 * 10_000_000,
                    "MediaStreams": [
                        {"Type": "Video", "Index": 0, "Codec": "h264"},
                        {"Type": "Audio", "Index": 1, "Codec": "aac", "Language": "fre"},
                    ],
                }],
            }
        elif path in ("Items/Filters2",):
            body = {"Genres": []}
        elif path == "Items/Filters":
            body = {"Years": [2025, 2024]}
        elif path == "Persons":
            body = result([])
        elif path.startswith("MediaSegments/"):
            body = {"Items": []}
        elif path.startswith("Sessions/"):
            self._send(204, b"", "text/plain")
            return
        elif path.startswith("AskFin/"):
            self._send(404, b"", "text/plain")
            return
        elif path.endswith("/Items") or path == "Users/u1/Items":
            items = CATALOG + [EPISODE]
            if "Ids" in query:
                wanted = set(query["Ids"].split(","))
                items = [row for row in items if row["Id"] in wanted]
            elif query.get("SearchTerm"):
                term = query["SearchTerm"].lower()
                items = [row for row in items if term in row["Name"].lower()]
            elif query.get("IsFavorite") == "true":
                items = [row for row in CATALOG if row["UserData"]["IsFavorite"]]
            elif query.get("ParentId") == "lib-series":
                items = SERIES
            elif query.get("ParentId") == "lib-films":
                items = MOVIES
            elif query.get("SortBy") == "Random":
                items = [row for row in CATALOG if row["UserData"]["PlayedPercentage"] == 0]
            if query.get("IncludeItemTypes") and "Ids" not in query:
                kinds = set(query["IncludeItemTypes"].split(","))
                items = [row for row in items if row["Type"] in kinds]
            body = result(items)
        elif "/Items/" in path:
            ident = path.rsplit("/", 1)[-1]
            found = next((row for row in CATALOG + [EPISODE] if row["Id"] == ident), None)
            if found:
                body = found
        if body is None:
            self._send(404, b"", "text/plain")
            return
        payload = json.dumps(body).encode()
        self._send(200, payload, "application/json")


def main():
    Handler.video = ensure_video()
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print(f"Serveur de démonstration sur http://127.0.0.1:{PORT}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
