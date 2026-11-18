import io, re, sys

FLAGS = ("--spring.cloud.nacos.discovery.enabled=true "
         "--spring.cloud.nacos.discovery.server-addr={addr} "
         "--spring.cloud.nacos.discovery.namespace=egova")


def main():
    rc = 0
    for p in sys.argv[1:]:
        try:
            s = io.open(p, encoding="utf-8", errors="replace").read()
        except FileNotFoundError:
            print("MISSING " + p)
            rc = 1
            continue
        # 清掉上一轮无效的大写下划线写法
        s = re.sub(r"--SPRING_CLOUD_NACOS_DISCOVERY_[A-Z_]+=[^\s\"]*", "", s)
        if "--spring.cloud.nacos.discovery.enabled" in s:
            print("ALREADY " + p)
            continue
        m = re.search(r"NACOS_URL=([0-9.]+:[0-9]+)", s)
        addr = m.group(1) if m else "127.0.0.1:8848"
        add = " " + FLAGS.format(addr=addr) + " "
        i = s.rfind('"')
        s = (s + add) if i == -1 else (s[:i] + add + s[i:])
        io.open(p, "w", encoding="utf-8").write(s)
        print("PATCHED " + p + " addr=" + addr)
    return rc


if __name__ == "__main__":
    sys.exit(main())
