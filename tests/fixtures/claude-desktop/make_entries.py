"""生成 Claude Desktop 缓存条目夹具（INTERFACE 3.15）。
运行：cd tests/fixtures/claude-desktop && python3.14 -I make_entries.py
依赖：Python 3.14 标准库 compression.zstd；测试运行时不需要 Python。"""
import gzip
import json
import pathlib
import struct
from compression import zstd

HERE = pathlib.Path(__file__).resolve().parent
ORG_A = "11111111-2222-4333-8444-555555555555"
ORG_B = "99999999-8888-4777-8666-555555555555"
BODY_NEW = (HERE.parent / "claude" / "oauth_usage_ok.json").read_bytes()
BODY_OLD = json.dumps({
    "five_hour": {"utilization": 18.0, "resets_at": "2026-12-12T08:20:00.000000+00:00"},
    "seven_day": {"utilization": 13.0, "resets_at": "2026-12-16T03:00:00+00:00"},
    "seven_day_sonnet": None, "seven_day_opus": None, "extra_usage": None,
    "limits": [
        {"kind": "session", "percent": 18, "resets_at": "2026-12-12T08:20:00Z"},
        {"kind": "weekly_all", "percent": 13, "resets_at": "2026-12-16T03:00:00Z"},
        {"kind": "weekly_scoped", "percent": 5, "resets_at": "2026-12-16T03:00:00Z",
         "scope": {"model": {"display_name": "Fable"}}},
    ],
}, separators=(",", ":")).encode()
DATE_NEW = "Sat, 12 Dec 2026 04:20:22 GMT"
DATE_OLD = "Sat, 12 Dec 2026 04:11:58 GMT"
KEY_A_NEW = f"1/0/https://claude.ai/api/organizations/{ORG_A}/usage?via=plan&pace=1"
KEY_A_OLD = f"1/0/https://claude.ai/api/organizations/{ORG_A}/usage?skip_spend=1"
KEY_B = f"1/0/https://claude.ai/api/organizations/{ORG_B}/usage"
KEY_NOT_USAGE = f"1/0/https://claude.ai/api/organizations/{ORG_A}/usage/history"
MAGIC = 0xFCFB6D1BA7725C30


def header(key: bytes) -> bytes:
    return struct.pack("<QIIII", MAGIC, 5, len(key), 0, 0)


def tail(date_item: str | None) -> bytes:
    items = [b"HTTP/1.1 200", b"content-type:application/json"]
    if date_item is not None:
        items.append(date_item.encode())
    items.append(b"cf-ray:SENTINEL-RAY")
    return b"\x00\x00\x00\x00" + b"\x00".join(items) + b"\x00\x00"


def entry(key: str, payload: bytes, date_item: str | None) -> bytes:
    k = key.encode()
    return header(k) + k + payload + tail(date_item)


def write(name: str, data: bytes) -> None:
    (HERE / name).write_bytes(data)


frame_new = zstd.compress(BODY_NEW)
assert frame_new[:4] == b"\x28\xb5\x2f\xfd"
write("entry_a_new.bin", entry(KEY_A_NEW, frame_new, f"date:{DATE_NEW}"))
write("entry_a_old.bin", entry(KEY_A_OLD, zstd.compress(BODY_OLD), f"date:{DATE_OLD}"))
write("entry_b.bin", entry(KEY_B, frame_new, f"date:{DATE_NEW}"))
write("entry_not_usage.bin", entry(KEY_NOT_USAGE, zstd.compress(b'{"x":1}'), f"date:{DATE_NEW}"))
write("entry_gzip.bin", entry(KEY_A_NEW, gzip.compress(BODY_NEW, mtime=0), f"date:{DATE_NEW}"))
k = KEY_A_NEW.encode()
write("entry_truncated.bin", header(k) + k + frame_new[: len(frame_new) // 2])
write("entry_bad_magic.bin", b"\x00" * 8 + entry(KEY_A_NEW, frame_new, f"date:{DATE_NEW}")[8:])
write("entry_no_date.bin", entry(KEY_A_NEW, frame_new, None))
write("entry_capital_date.bin", entry(KEY_A_NEW, frame_new, f"Date:{DATE_NEW}"))
print("ok")
