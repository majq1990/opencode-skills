import io, re, sys

PAT = re.compile(r"--(NACOS|SPRING_CLOUD_NACOS)_[A-Za-z_]+=[^\s\"]*|\s--spring\.cloud\.nacos\.[^\s\"]*")


def main():
    if len(sys.argv) < 2:
        print("usage: strip_nacos_args.py <envfile> [...]")
        return 2
    rc = 0
    for p in sys.argv[1:]:
        try:
            s = io.open(p, encoding="utf-8", errors="replace").read()
        except FileNotFoundError:
            print("MISSING " + p)
            rc = 1
            continue
        s2, n = PAT.subn("", s)
        if n:
            io.open(p, "w", encoding="utf-8").write(s2)
            print(f"STRIPPED {p} removed={n}")
        else:
            print("CLEAN " + p)
    return rc


if __name__ == "__main__":
    sys.exit(main())
