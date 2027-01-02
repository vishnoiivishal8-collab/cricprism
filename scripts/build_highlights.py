import json
import os
import pathlib
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

URL = os.environ.get("SUPABASE_URL", "").strip().rstrip("/")
KEY = os.environ.get("SUPABASE_SERVICE_ROLE_KEY", "").strip()
BUCKET = os.environ.get("CLIP_BUCKET", "cricprism-clips").strip()
ROOM = re.sub(r"[^A-Za-z0-9_-]", "", os.environ.get("ROOM_CODE", "").strip().upper())
KEEP_RAW = os.environ.get("KEEP_RAW", "false").strip().lower() == "true"

if not URL or not KEY or not ROOM:
    print("ERR: SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, ROOM_CODE required")
    sys.exit(1)

HDR = {"apikey": KEY, "Authorization": f"Bearer {KEY}"}
WORK = pathlib.Path("/tmp/cp_hl")
WORK.mkdir(parents=True, exist_ok=True)
VF = "scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2,fps=30"

def enc(path):
    return urllib.parse.quote(path.strip("/"), safe="/")

def req_json(method, endpoint, body=None):
    data = json.dumps(body).encode() if body is not None else None
    hdr = {**HDR, "Content-Type": "application/json"} if body is not None else dict(HDR)
    req = urllib.request.Request(f"{URL}{endpoint}", data=data, headers=hdr, method=method)
    with urllib.request.urlopen(req, timeout=60) as resp:
        raw = resp.read().decode()
        return json.loads(raw) if raw.strip() else None

def list_items(prefix):
    return req_json("POST", f"/storage/v1/object/list/{BUCKET}", {"prefix": prefix.strip("/"), "limit": 1000, "offset": 0}) or []

def download_file(remote_path, local_path):
    req = urllib.request.Request(f"{URL}/storage/v1/object/{BUCKET}/{enc(remote_path)}", headers=HDR, method="GET")
    with urllib.request.urlopen(req, timeout=120) as resp:
        pathlib.Path(local_path).write_bytes(resp.read())

def upload_file(remote_path, local_path):
    data = pathlib.Path(local_path).read_bytes()
    hdr = {**HDR, "Content-Type": "video/mp4", "x-upsert": "true"}
    req = urllib.request.Request(f"{URL}/storage/v1/object/{BUCKET}/{enc(remote_path)}", data=data, headers=hdr, method="POST")
    with urllib.request.urlopen(req, timeout=180) as resp:
        if resp.status not in (200, 201):
            raise RuntimeError(f"Upload HTTP {resp.status}")

def delete_paths(paths):
    deleted = 0
    for i in range(0, len(paths), 50):
        batch = paths[i : i + 50]
        req_json("DELETE", f"/storage/v1/object/{BUCKET}", {"prefixes": batch})
        deleted += len(batch)
    return deleted

def ball_sort_key(folder_name):
    m = re.search(r"_B(\d+)$", folder_name)
    return (0, int(m.group(1)), folder_name) if m else (1, 0, folder_name)

def cam_num(filename):
    m = re.search(r"cam_(\d+)\.mp4$", filename)
    return int(m.group(1)) if m else 999

def has_audio(src):
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "a", "-show_entries", "stream=index", "-of", "csv=p=0", str(src)],
        capture_output=True, text=True,
    )
    return bool(out.stdout.strip())

def normalize_clip(src, dst):
    base = ["ffmpeg", "-y", "-i", str(src)]
    if has_audio(src):
        cmd = base + ["-vf", VF, "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "veryfast", "-crf", "24", "-c:a", "aac", "-ar", "44100", "-ac", "2", str(dst)]
    else:
        cmd = base + ["-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo", "-shortest", "-map", "0:v:0", "-map", "1:a:0", "-vf", VF, "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "veryfast", "-crf", "24", "-c:a", "aac", "-ar", "44100", "-ac", "2", str(dst)]
    subprocess.run(cmd, check=True)

preferred_cam = None
try:
    tl = req_json("GET", f"/storage/v1/object/{BUCKET}/{enc(f'{ROOM}/timeline.json')}")
    segs = tl.get("segments", []) if isinstance(tl, dict) else []
    if segs:
        preferred_cam = int(segs[-1].get("cam", 0) or 0) or None
    print(f"TIMELINE: {len(segs)} segments (preferred cam: {preferred_cam})")
except (urllib.error.HTTPError, urllib.error.URLError, json.JSONDecodeError, ValueError):
    print("TIMELINE: not found/invalid, using available cam clips")

top = list_items(ROOM)
ball_folders = sorted(
    [x["name"] for x in top if x.get("id") is None and not str(x.get("name", "")).endswith((".json", ".mp4"))],
    key=ball_sort_key,
)
if not ball_folders:
    print(f"NO CLIP FOLDERS in {BUCKET}/{ROOM}")
    sys.exit(0)

all_raw = []
norm_paths = []
for folder in ball_folders:
    files = list_items(f"{ROOM}/{folder}")
    mp4s = sorted([x["name"] for x in files if str(x["name"]).endswith(".mp4")], key=cam_num)
    if not mp4s:
        continue
    for fn in mp4s:
        all_raw.append(f"{ROOM}/{folder}/{fn}")
    chosen = f"cam_{preferred_cam}.mp4" if preferred_cam is not None and f"cam_{preferred_cam}.mp4" in mp4s else mp4s[0]
    src = WORK / f"{folder}_{chosen}"
    dst = WORK / f"{folder}_norm.mp4"
    print(f"DL: {ROOM}/{folder}/{chosen}")
    try:
        download_file(f"{ROOM}/{folder}/{chosen}", src)
        if src.stat().st_size == 0:
            print(f"SKIP empty: {folder}/{chosen}")
            continue
        normalize_clip(src, dst)
        norm_paths.append(dst)
    except (subprocess.CalledProcessError, urllib.error.URLError, OSError) as exc:
        print(f"SKIP bad clip {folder}/{chosen}: {exc}")

if not norm_paths:
    print("NO VALID MP4 CLIPS TO MERGE")
    sys.exit(0)

concat_txt = WORK / "list.txt"
concat_txt.write_text("\n".join("file '" + str(p).replace("'", "'\\''") + "'" for p in norm_paths) + "\n")
out_mp4 = WORK / "highlights.mp4"
subprocess.run(["ffmpeg", "-y", "-f", "concat", "-safe", "0", "-i", str(concat_txt), "-c", "copy", "-movflags", "+faststart", str(out_mp4)], check=True)
mb = out_mp4.stat().st_size / (1024 * 1024)
print(f"READY: highlights.mp4 ({mb:.2f} MB from {len(norm_paths)} clips)")

dest = f"{ROOM}/highlights.mp4"
upload_file(dest, out_mp4)
print(f"UPLOADED: {BUCKET}/{dest}")

if KEEP_RAW:
    print(f"KEEP_RAW=true: {len(all_raw)} raw clips kept")
else:
    n = delete_paths(all_raw)
    print(f"AUTO-DELETED: {n} raw clips")
