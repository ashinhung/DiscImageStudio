#!/usr/bin/env python3
"""End-to-end regression tests for DiscImageStudio.MacBridge (RPC worker + binary streaming)."""

from __future__ import annotations

import base64
import json
import os
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
BRIDGE_DLL = REPO_ROOT / "src/DiscImageStudio.MacBridge/bin/Release/net10.0/disc-image-studio-bridge.dll"


def write_test_png(path: Path, width: int = 128, height: int = 128) -> None:
    """Write a valid RGBA PNG (concentric radial ring pattern) without external dependencies."""
    raw = bytearray()
    cx, cy = width / 2.0, height / 2.0
    for y in range(height):
        raw.append(0)  # filter type 0
        for x in range(width):
            dx, dy = x - cx, y - cy
            r = (dx * dx + dy * dy) ** 0.5
            if int(r / 8) % 2 == 0:
                raw.extend((32, 180, 240, 255))
            else:
                raw.extend((240, 240, 240, 255))

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(raw))) + chunk(b"IEND", b"")
    path.write_bytes(png)


class RpcClient:
    def __init__(self) -> None:
        self.proc = subprocess.Popen(
            ["dotnet", str(BRIDGE_DLL), "rpc"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        self._seq = 0

    def call(self, method: str, params: dict | None = None) -> tuple[dict, list[dict]]:
        self._seq += 1
        req_id = f"req-{self._seq}"
        payload = {"id": req_id, "method": method}
        if params is not None:
            payload["params"] = params
        assert self.proc.stdin is not None and self.proc.stdout is not None
        self.proc.stdin.write(json.dumps(payload) + "\n")
        self.proc.stdin.flush()

        progress: list[dict] = []
        while True:
            line = self.proc.stdout.readline()
            if not line:
                stderr = self.proc.stderr.read() if self.proc.stderr else ""
                raise RuntimeError(f"Bridge exited early while waiting for {method}. stderr={stderr}")
            msg = json.loads(line)
            if msg.get("type") == "progress":
                progress.append(msg)
                continue
            if msg.get("type") == "response" and msg.get("id") == req_id:
                if not msg.get("ok"):
                    raise AssertionError(f"RPC {method} failed: {msg.get('error')}")
                return msg["result"], progress

    def close(self) -> None:
        try:
            self.call("shutdown")
        finally:
            self.proc.wait(timeout=10)


def main() -> int:
    if not BRIDGE_DLL.exists():
        print(f"Missing bridge binary at {BRIDGE_DLL}. Build Release first.", file=sys.stderr)
        return 1

    with tempfile.TemporaryDirectory(prefix="dis-macbridge-test-") as tmp:
        tmp_dir = Path(tmp)
        src_png = tmp_dir / "design.png"
        write_test_png(src_png, 256, 256)

        data_dir = tmp_dir / "payload_files"
        data_dir.mkdir()
        (data_dir / "readme.txt").write_text("Hello DiscImageStudio macOS!\n" * 50, encoding="utf-8")

        client = RpcClient()
        try:
            # 1. Ping & capabilities
            pong, _ = client.call("ping")
            assert pong["pong"] is True and pong["protocolVersion"] == 1
            caps, _ = client.call("capabilities")
            assert caps["builtInPresets"]["cd"] >= 3
            assert caps["builtInPresets"]["dvd"] >= 5
            assert caps["builtInPresets"]["bd"] >= 3
            print("[OK] ping & capabilities:", caps["builtInPresets"])

            # 2. Presets list
            presets, _ = client.call("presets.list")
            assert presets["schemaVersion"] == 4
            assert len(presets["cdPresets"]) >= 3
            print(f"[OK] presets.list: CD={len(presets['cdPresets'])}, DVD={len(presets['dvdPresets'])}, BD={len(presets['bluRayPresets'])}")

            # 3. Project save & load round-trip
            proj_path = tmp_dir / "sample.discproj"
            proj_doc = {
                "schemaVersion": 2,
                "name": "macOS Test Disc",
                "discFamily": "cd",
                "geometry": {
                    "innerRadiusMm": 24.5,
                    "outerRadiusMm": 56.8,
                    "sectors": 1000,
                    "pitchLinear": 0,
                    "pitchQuadratic": 0,
                    "pitchCubic": 0,
                    "usableSectors": 998,
                },
                "layers": [
                    {
                        "id": "layer-1",
                        "name": "Ring Art",
                        "imagePath": str(src_png),
                        "visible": True,
                        "translateXMm": 0,
                        "translateYMm": 0,
                        "rotationDeg": 0,
                        "scale": 1.0,
                    }
                ],
                "outputs": {
                    "outputPath": str(tmp_dir / "out.wav"),
                    "writeCue": True,
                    "dataDirectory": "",
                    "volumeLabel": "MAC_DISC",
                    "interleave": True,
                },
                "calibrationSessionPath": None,
                "thumbnailPngBase64": None,
                "createdUtc": "2026-12-23T00:00:00Z",
                "modifiedUtc": "2026-12-23T00:00:00Z",
                "tone": {"ditherStrength": 0.75, "levels": 2, "brightness": 0, "srgbLinearization": False},
            }
            client.call("project.save", {"path": str(proj_path), "document": proj_doc})
            loaded, _ = client.call("project.load", {"path": str(proj_path)})
            assert loaded["name"] == "macOS Test Disc"
            print("[OK] project.save & project.load round-trip")

            # 4. Data region planner
            layout, _ = client.call(
                "layout.dataRegions",
                {
                    "discFamily": "dvd",
                    "dataDirectory": str(data_dir),
                    "volumeLabel": "MAC_DVD",
                    "filesAtOuterRing": True,
                    "geometry": {
                        "innerRadiusMm": 24.0,
                        "outerRadiusMm": 58.0,
                        "sectors": 2295104,
                        "usableSectors": 2294496,
                    },
                },
            )
            assert not layout["capacityExceeded"] and layout["fileCount"] == 1 and len(layout["regions"]) >= 1
            print(f"[OK] layout.dataRegions: {len(layout['regions'])} region(s), files={layout['fileCount']}")

            # 5. Live tone preview & design projection (CD & BD)
            cd_tone_png = tmp_dir / "cd_tone.png"
            client.call(
                "preview.tone",
                {
                    "discFamily": "cd",
                    "sourceImage": str(src_png),
                    "outputPath": str(cd_tone_png),
                    "geometry": {"innerRadiusMm": 24.5, "outerRadiusMm": 56.8, "sectors": 1000, "usableSectors": 998},
                    "tone": {"ditherStrength": 0.75, "levels": 2, "brightness": 0, "srgbLinearization": False},
                    "size": 256,
                },
            )
            assert cd_tone_png.stat().st_size > 100

            bd_proj_png = tmp_dir / "bd_proj.png"
            client.call(
                "preview.projection",
                {
                    "discFamily": "bd",
                    "sourceImage": str(src_png),
                    "outputPath": str(bd_proj_png),
                    "generatedGeometry": {"innerRadiusMm": 24.0, "outerRadiusMm": 58.0, "sectors": 12219392, "usableSectors": 12219392},
                    "previewSize": 256,
                },
            )
            assert bd_proj_png.stat().st_size > 100
            print("[OK] preview.tone (CD) & preview.projection (BD)")

            # 6. Export CD WAV + readback preview
            out_wav = tmp_dir / "tiny_cd.wav"
            export_res, export_prog = client.call(
                "export.image",
                {
                    "discFamily": "cd",
                    "sourceImage": str(src_png),
                    "outputPath": str(out_wav),
                    "geometry": {"innerRadiusMm": 24.5, "outerRadiusMm": 56.8, "sectors": 500, "usableSectors": 498},
                    "tone": {"ditherStrength": 0.75, "levels": 2, "brightness": 0, "srgbLinearization": False},
                    "interleave": True,
                    "writeCue": True,
                },
            )
            expected_wav_bytes = 44 + 498 * 2352
            assert out_wav.stat().st_size == expected_wav_bytes, f"Expected {expected_wav_bytes}, got {out_wav.stat().st_size}"
            assert (tmp_dir / "tiny_cd.cue").exists()

            readback_png = tmp_dir / "cd_readback.png"
            client.call(
                "preview.readback",
                {
                    "discFamily": "cd",
                    "artifactPath": str(out_wav),
                    "outputPath": str(readback_png),
                    "actualGeometry": {"innerRadiusMm": 24.5, "outerRadiusMm": 56.8, "sectors": 500, "usableSectors": 498},
                    "previewSize": 256,
                    "samplesPerSector": 16,
                    "deinterleave": True,
                },
            )
            assert readback_png.stat().st_size > 100
            print(f"[OK] export.image (CD WAV={out_wav.stat().st_size} B, {len(export_prog)} progress events) & preview.readback")

            # 7. Calibration target + contour suggestion + photo rectification
            cal_target, _ = client.call(
                "calibration.createTarget",
                {
                    "stage": "fine",
                    "parameters": {
                        "kind": "cd",
                        "innerRadiusMm": 24.5,
                        "outerRadiusMm": 56.8,
                        "sectors": 359849,
                        "linearDensity": 1200.0,
                        "usableSectors": 359847,
                    },
                },
            )
            assert cal_target["schemaVersion"] == 14

            contours, _ = client.call("calibration.suggestContours", {"photoPath": str(src_png), "count": 8})
            rect_png = tmp_dir / "rectified.png"
            rect_res, _ = client.call(
                "calibration.rectifyPhoto",
                {
                    "photoPath": str(src_png),
                    "outputPath": str(rect_png),
                    "outerBoundary": contours["outer"],
                    "holeBoundary": contours["hole"],
                    "physicalOuterRadiusMm": 60.0,
                    "pixelSize": 256,
                },
            )
            assert rect_png.stat().st_size > 100 and rect_res["pixelSize"] == 256
            print("[OK] calibration.createTarget, suggestContours, rectifyPhoto")

        finally:
            client.close()

        # 8. Binary streaming mode test (CD little-endian PCM to stdout)
        stream_req = {
            "discFamily": "cd",
            "sourceImage": str(src_png),
            "geometry": {"innerRadiusMm": 24.5, "outerRadiusMm": 56.8, "sectors": 300, "usableSectors": 298},
            "tone": {"ditherStrength": 0.75, "levels": 2, "brightness": 0, "srgbLinearization": False},
            "interleave": True,
            "cdLittleEndian": True,
        }
        req_b64 = base64.b64encode(json.dumps(stream_req).encode("utf-8")).decode("ascii")
        proc = subprocess.run(
            ["dotnet", str(BRIDGE_DLL), "stream", "--request-base64", req_b64],
            capture_output=True,
            check=True,
        )
        expected_pcm = 298 * 2352
        assert len(proc.stdout) == expected_pcm, f"Expected {expected_pcm} PCM bytes, got {len(proc.stdout)}"
        events = [json.loads(line) for line in proc.stderr.decode("utf-8").splitlines() if line.strip()]
        assert any(e["event"] == "ready" for e in events)
        assert any(e["event"] == "complete" for e in events)
        print(f"[OK] stream mode: {len(proc.stdout)} bytes exact PCM on stdout, {len(events)} JSON event frames on stderr")

    print("\nALL MAC BRIDGE REGRESSION TESTS PASSED!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
