import io, re, sys

ENABLE = "--SPRING_CLOUD_NACOS_DISCOVERY_ENABLED=true"
ADDR_KEY = "--SPRING_CLOUD_NACOS_DISCOVERY_SERVER_ADDR="


def main():
    if len(sys.argv) < 2:
        print("usage: patch_env.py <envfile> [<envfile>...]")
        return 2
    rc = 0
    for p in sys.argv[1:]:
        try:
            s = io.open(p, encoding="utf-8", errors="replace").read()
        except FileNotFoundError:
            print("MISSING " + p)
            rc = 1
            continue
        if ENABLE in s:
            print("ALREADY " + p)
            continue
        m = re.search(r"NACOS_URL=([0-9.]+:[0-9]+)", s)
        addr = m.group(1) if m else "127.0.0.1:8848"
        add = " " + ENABLE + " " + ADDR_KEY + addr + " "
        i = s.rfind('"')
        s = (s + add) if i == -1 else (s[:i] + add + s[i:])
        io.open(p, "w", encoding="utf-8").write(s)
        print("PATCHED " + p + " addr=" + addr)
    return rc


if __name__ == "__main__":
    sys.exit(main())
