nohup python3 -c 'n = 24 << 30
b = bytearray(n)
b[::4096] = b"\x01" * (n >> 12)
import time
time.sleep(900)' >/dev/null 2>&1 &
echo touching started
