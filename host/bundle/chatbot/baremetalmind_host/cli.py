"""BareMetalMind chatbot CLI.
Windows: py -m baremetalmind_host.cli --chat | --serve | --demo
Pi:      python3 -m baremetalmind_host.cli --chat | --serve | --demo
Simulator backend: exact tile arithmetic, tiny memorised-world model
(hello / capital of wales / count to three / what are you ...).
Not a general LLM. Hardware untested."""
from __future__ import annotations
import argparse, sys
from .backend import SimulatorBackend, HardwareBackend
DEMO=["hello","capital of wales","count to three","what are you",
      "where do i live","what is piranha","do you have a cpu"]
def main(argv=None):
    ap=argparse.ArgumentParser(prog="baremetalmind-host")
    ap.add_argument("--chat",action="store_true")
    ap.add_argument("--demo",action="store_true")
    ap.add_argument("--serve",action="store_true",help="HTTP API server")
    ap.add_argument("--serve-host",default="127.0.0.1")
    ap.add_argument("--serve-port",type=int,default=8766)
    ap.add_argument("--backend",choices=["simulator","hardware"],default="simulator")
    ap.add_argument("--prompt",help="single prompt, print answer, exit")
    args=ap.parse_args(argv)
    backend=SimulatorBackend() if args.backend=="simulator" else HardwareBackend()
    if args.serve:
        from .server import serve
        return serve(backend,host=args.serve_host,port=args.serve_port)
    if args.demo:
        print("BAREMETALMIND - NO CPU, NO OS (simulator, exact tile arithmetic)")
        for p in DEMO:
            print(f"> {p}\n{backend.generate_text(p)}")
        return 0
    if args.prompt:
        print(backend.generate_text(args.prompt)); return 0
    print("BAREMETALMIND - NO CPU, NO OS (simulator)")
    print("Tiny memorised-world model. Try: hello / capital of wales / help")
    try:
        while True:
            line=input("> ").strip()
            if line: print(backend.generate_text(line))
    except (KeyboardInterrupt,EOFError):
        print()
    return 0
if __name__=="__main__":
    sys.exit(main())
