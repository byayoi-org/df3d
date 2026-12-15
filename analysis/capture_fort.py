"""Record only incoming df3d viewer packets from the read-only collector."""
from collections import Counter
from hashlib import sha256
from pathlib import Path
import datetime
import json
import os
import struct
import subprocess
import time
from threading import Timer

LOCAL = Path(__file__).resolve().parents[1]/'.local'


def capture(seconds=6):
    reader = LOCAL/('reader.exe' if os.name=='nt' else 'reader')
    dest = LOCAL/'audit'
    dest.mkdir(exist_ok=True)
    began = datetime.datetime.now(datetime.timezone.utc).isoformat()
    start = time.monotonic()
    recording = bytearray()
    header = None
    counts = Counter()
    status = ''
    process = subprocess.Popen([reader],stdout=subprocess.PIPE,
        creationflags=subprocess.CREATE_NO_WINDOW if os.name=='nt' else 0)
    timeout = Timer(seconds+10,process.terminate)
    timeout.start()
    try:
        while time.monotonic()-start<seconds:
            prefix = process.stdout.read(4)
            if len(prefix)!=4:
                break
            size, = struct.unpack('<I',prefix)
            if not 1<=size<128*1024*1024:
                raise ValueError('Packet size')
            packet = process.stdout.read(size)
            if len(packet)!=size:
                break
            kind = chr(packet[0])
            if kind=='S':
                status = packet[1:].decode('utf-8','replace')
                continue
            if kind=='H':
                pid,w,h,z,x,y,level,paused,reset = struct.unpack_from('<9I',packet,1)
                if reset:
                    recording.clear()
                    counts.clear()
                header = dict(pid=pid,dimensions=[w,h,z],viewport=[x,y,level],paused=bool(paused))
            counts[kind]+=1
            recording.extend(prefix+packet)
    finally:
        timeout.cancel()
        process.terminate()
        process.wait(timeout=5)
    if not header or not (counts['T'] or counts['D']) or not (counts['O'] or counts['B']):
        raise RuntimeError(f'Incomplete live stream {status} {counts}')
    digest = sha256(recording).hexdigest()
    name = 'df-'+digest[:16]+'.bin'
    (dest/name).write_bytes(recording)
    info = dict(header,start_utc=began,packets=counts,bytes=len(recording),sha256=digest,
                path=name,collector_sha256=sha256(reader.read_bytes()).hexdigest())
    (dest/'df-live.json').write_text(json.dumps(info,indent=2),'utf8')
    return info


if __name__=='__main__':
    print(json.dumps(capture(),indent=2))
