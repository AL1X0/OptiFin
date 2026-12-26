"""Résume les rapports de plantage d'OptiFin (~/Library/Logs/DiagnosticReports) dans le journal de la CI."""
import glob
import json
import os

for path in glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/OptiFin*.ips")):
    with open(path) as f:
        f.readline()  # en-tête
        report = json.load(f)
    print(os.path.basename(path), report.get("exception"), report.get("termination"), report.get("asi"))
    images = report["usedImages"]
    for frame in report["threads"][report.get("faultingThread", 0)]["frames"][:25]:
        print("   ", images[frame["imageIndex"]].get("name"), frame.get("symbol", hex(frame["imageOffset"])))
