"""Opens an encrypted sample with an unrelated implementation (pip install iphone_backup_decrypt).
Usage: satchel-check write-sample DIR && python crosscheck.py DIR/00008140-SAMPLE0000000001"""
import sys, sqlite3, tempfile, os
from iphone_backup_decrypt import EncryptedBackup
b = EncryptedBackup(backup_directory=sys.argv[1], passphrase="correct horse")
with tempfile.TemporaryDirectory() as t:
    p = os.path.join(t, "sms.db")
    b.extract_file(relative_path="Library/SMS/sms.db", output_filename=p)
    n = sqlite3.connect(p).execute("select count(*) from message").fetchone()[0]
    jpg = b.extract_file_as_bytes("Media/DCIM/100APPLE/IMG_1200.JPG")
print("messages:", n, "| photo is a JPEG:", jpg[:2] == b"\xff\xd8" and jpg[-2:] == b"\xff\xd9")
