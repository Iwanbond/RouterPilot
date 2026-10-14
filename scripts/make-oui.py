#!/usr/bin/env python3
"""Builds Sources/RouterPilotKit/Resources/oui.txt from the IEEE MA-L registry.

    curl -o /tmp/oui.csv https://standards-oui.ieee.org/oui/oui.csv
    python3 scripts/make-oui.py /tmp/oui.csv

One line per prefix, "AABBCC<TAB>Brand", sorted, brand names shortened to
what a person would call the maker ("Samsung Electronics Co.,Ltd" -> Samsung).
"""
import csv
import re
import sys
from datetime import date
from pathlib import Path

BRANDS = [
    (r"\bapple\b", "Apple"), (r"samsung", "Samsung"), (r"xiaomi", "Xiaomi"),
    (r"huawei device|huawei tech|\bhuawei\b", "Huawei"), (r"honor device", "Honor"),
    (r"oneplus", "OnePlus"), (r"\boppo\b|guangdong oppo", "OPPO"), (r"vivo mobile", "vivo"),
    (r"realme", "realme"), (r"google", "Google"), (r"amazon", "Amazon"),
    (r"sony interactive", "Sony PlayStation"), (r"\bsony\b", "Sony"), (r"nintendo", "Nintendo"),
    (r"microsoft", "Microsoft"), (r"lg electronics|lg innotek", "LG"), (r"tp-link|tp link", "TP-Link"),
    (r"espressif", "Espressif"), (r"lumi united", "Aqara"), (r"yeelink", "Yeelight"),
    (r"tuya", "Tuya"), (r"intel corporate|\bintel\b", "Intel"), (r"realtek", "Realtek"),
    (r"mediatek", "MediaTek"), (r"qualcomm", "Qualcomm"), (r"raspberry pi", "Raspberry Pi"),
    (r"asustek|\basus\b", "ASUS"), (r"\bdell\b", "Dell"), (r"hewlett packard|\bhp inc", "HP"),
    (r"lenovo", "Lenovo"), (r"motorola", "Motorola"), (r"\bnokia\b", "Nokia"), (r"\bzte\b", "ZTE"),
    (r"hon hai|foxconn", "Foxconn"), (r"murata", "Murata"), (r"roku", "Roku"),
    (r"keenetic", "Keenetic"), (r"mikrotik|routerboard", "MikroTik"), (r"ubiquiti", "Ubiquiti"),
    (r"netgear", "Netgear"), (r"d-link", "D-Link"), (r"zyxel", "Zyxel"), (r"synology", "Synology"),
    (r"canon", "Canon"), (r"seiko epson|\bepson\b", "Epson"), (r"brother industries", "Brother"),
    (r"philips|signify", "Philips"), (r"sonos", "Sonos"), (r"bose", "Bose"),
    (r"hisense", "Hisense"), (r"\btcl\b", "TCL"), (r"\bvalve\b", "Valve"), (r"garmin", "Garmin"),
    (r"dreame", "Dreame"), (r"roborock", "Roborock"), (r"ecovacs", "Ecovacs"),
    (r"yandex", "Yandex"), (r"sber", "Sber"), (r"hikvision", "Hikvision"), (r"dahua", "Dahua"),
    (r"ezviz", "EZVIZ"), (r"shelly|allterco", "Shelly"), (r"sonoff|itead", "Sonoff"),
    (r"nvidia", "NVIDIA"), (r"cisco", "Cisco"), (r"arris", "ARRIS"), (r"technicolor", "Technicolor"),
    (r"sagemcom", "Sagemcom"), (r"panasonic", "Panasonic"), (r"sharp corp", "Sharp"),
    (r"toshiba", "Toshiba"), (r"\bacer\b", "Acer"), (r"micro-star|\bmsi\b", "MSI"),
    (r"gigabyte|giga-byte", "Gigabyte"), (r"azurewave", "AzureWave"), (r"liteon|lite-on", "Lite-On"),
    (r"wistron", "Wistron"), (r"compal", "Compal"), (r"pegatron", "Pegatron"), (r"quanta", "Quanta"),
    (r"chongqing fugui", "Fugui"), (r"meizu", "Meizu"), (r"\bnothing tech", "Nothing"),
    (r"fitbit", "Fitbit"), (r"withings", "Withings"), (r"ring llc", "Ring"), (r"\barlo\b", "Arlo"),
    (r"ecobee", "ecobee"), (r"nest labs", "Google Nest"), (r"\bjbl\b|harman", "Harman"),
    (r"marshall", "Marshall"), (r"bang & olufsen", "Bang & Olufsen"), (r"\bxbox\b", "Microsoft"),
]
CITIES = (r"^(shenzhen|beijing|shanghai|guangzhou|guangdong|hangzhou|zhejiang|jiangsu|dongguan|xiamen|"
          r"fujian|chongqing|wuhan|hui ?zhou|suzhou|nanjing|qingdao|tianjin|chengdu|ningbo|zhuhai|foshan|"
          r"zhongshan|hefei|changsha|jiangxi|sichuan|shandong|anhui|hunan)\s+")
SUFFIX = re.compile(
    r"[\s,.]*\b(co\.?,?\s*ltd\.?|co\.?|ltd\.?|limited|inc\.?|incorporated|corporation|corp\.?|gmbh|ag|llc|"
    r"l\.l\.c\.?|s\.a\.?|sas|s\.p\.a\.?|b\.v\.?|bv|pty|pte|oy|ab|a/s|plc|kg|srl|s\.r\.l\.?|"
    r"electronics?|technologies|technology|tech|communications?|international|holdings?|industrial|"
    r"industries|manufacturing|mobile|software|systems?|networks?|digital|intelligent|smart|group|company)\.?\s*$",
    re.I)


def brand(org: str) -> str:
    low = org.lower()
    for pattern, name in BRANDS:
        if re.search(pattern, low):
            return name
    s = re.sub(CITIES, "", org.strip(), flags=re.I)
    for _ in range(6):
        t = SUFFIX.sub("", s).strip(" ,.-")
        if t == s or not t:
            break
        s = t
    return re.sub(r"\s+", " ", s)[:40] or org.strip()[:40]


def main() -> None:
    src = Path(sys.argv[1] if len(sys.argv) > 1 else "/tmp/oui.csv")
    out = Path(__file__).resolve().parent.parent / "Sources/RouterPilotKit/Resources/oui.txt"
    rows = {}
    with src.open(newline="", encoding="utf-8") as f:
        for r in csv.DictReader(f):
            if r["Registry"] != "MA-L":
                continue
            p = r["Assignment"].strip().upper()
            if re.fullmatch(r"[0-9A-F]{6}", p):
                rows[p] = brand(r["Organization Name"]).replace("\t", " ")
    lines = [f"# IEEE MA-L, {date.today().isoformat()}, scripts/make-oui.py"]
    lines += [f"{p}\t{rows[p]}" for p in sorted(rows)]
    out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"{len(rows)} prefixes -> {out} ({out.stat().st_size // 1024} KB)")


if __name__ == "__main__":
    main()
